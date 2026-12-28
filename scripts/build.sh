#!/bin/zsh
# Builds viebView and installs it into /Applications.
# Intermediate files live in ~/Library/Caches/viebView-build, never in this (synced) folder.
#
#   scripts/build.sh            build and install
#   scripts/build.sh --run      ... and launch it
#   scripts/build.sh --clean    remove the build cache
#   scripts/build.sh --test     build a copy for testing in the build cache, leave the installed one alone
#   scripts/build.sh --quick    the same without optimising: seconds instead of minutes, not for measuring speed
set -euo pipefail

ROOT="${0:A:h:h}"
CACHE="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}"
APP="${VIEBVIEW_INSTALL_DIR:-/Applications}/viebView.app"
export VIEBVIEW_BUILD_CACHE="$CACHE"

if [[ "${1:-}" == "--clean" ]]; then rm -rf "$CACHE"; echo "Removed $CACHE"; exit 0; fi

# SwiftUI macros need the full Xcode, not just the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  XCODE="$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | head -1)"
  [[ -z "$XCODE" && -d /Applications/Xcode.app ]] && XCODE=/Applications/Xcode.app
  [[ -n "$XCODE" ]] || { echo "✗ Xcode is needed to build"; exit 1; }
  export DEVELOPER_DIR="$XCODE/Contents/Developer"
fi

mkdir -p "$CACHE"
"$ROOT/scripts/build-ffmpeg.sh"

if [[ "${1:-}" == "--quick" ]]; then
  # Incremental, in a cache of its own; icon and Info.plist come from the last full test build.
  LOG="$CACHE/quick.log"; QUICK="$CACHE/quick/viebView.app"
  if ! swift build --package-path "$ROOT" --scratch-path "$CACHE/spm-debug" > "$LOG" 2>&1; then
    sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E "error:" | sort -u | head -30; echo "✗ Build failed ($LOG)"; exit 1
  fi
  mkdir -p "$QUICK/Contents/MacOS"
  [[ -d "$QUICK/Contents/Resources" ]] || cp -R "$CACHE/test/viebView.app/Contents/Resources" "$QUICK/Contents/Resources"
  cp "$ROOT/Resources/Licenses/"* "$QUICK/Contents/Resources/"
  cp -R "$ROOT/Resources/Words/"*.lproj "$QUICK/Contents/Resources/"
  cp "$CACHE/test/viebView.app/Contents/Info.plist" "$QUICK/Contents/Info.plist"
  cp "$CACHE/spm-debug/debug/viebView" "$QUICK/Contents/MacOS/viebView"
  vtool -set-build-version macos 26.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$QUICK/Contents/MacOS/viebView" "$QUICK/Contents/MacOS/viebView" 2>/dev/null || true
  codesign --force --sign "$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}')" --options runtime "$QUICK" 2>/dev/null
  # The demo is an app of its own: with settings and a Keychain apart, a test can't touch the real one's.
  DEMO="$CACHE/quick/viebView Demo.app"
  rm -rf "$DEMO"; cp -Rc "$QUICK" "$DEMO"
  plutil -replace CFBundleIdentifier -string app.glassfin.demo "$DEMO/Contents/Info.plist"
  codesign --force --sign "$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}')" --options runtime "$DEMO" 2>/dev/null
  echo "✓ $QUICK"; exit 0
fi

echo "› Compiling"
LOG="$CACHE/build.log"
if ! swift build --package-path "$ROOT" -c release --scratch-path "$CACHE/spm" > "$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u | head -30
  echo "✗ Build failed (full log: $LOG)"
  exit 1
fi

echo "› Assembling"
STAGE="$CACHE/stage/viebView.app"
rm -rf "$CACHE/stage"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$CACHE/spm/release/viebView" "$STAGE/Contents/MacOS/viebView"
strip -x "$STAGE/Contents/MacOS/viebView" 2>/dev/null || true
# SwiftPM can record the deployment target as the SDK version; macOS then draws an older design.
SDK="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos 26.0 "$SDK" -replace -output "$STAGE/Contents/MacOS/viebView" "$STAGE/Contents/MacOS/viebView" 2>/dev/null || true
cp "$ROOT/Resources/Info.plist" "$STAGE/Contents/Info.plist"
cp "$ROOT/Resources/Licenses/"* "$STAGE/Contents/Resources/"
# English and German. Checked first: one wrong character in such a file, and none of its texts are found.
plutil -lint -s "$ROOT/Resources/Words/"*.lproj/*.strings
cp -R "$ROOT/Resources/Words/"*.lproj "$STAGE/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)" "$STAGE/Contents/Info.plist"
# The newest entry of the release notes is the version.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(sed -nE 's/.*Release\(version: "([^"]+)".*/\1/p' "$ROOT/Sources/viebView/App/Releases.swift" | head -1)" "$STAGE/Contents/Info.plist"
# Icon Composer file → layered Liquid Glass icon, plus an .icns for older places.
xcrun actool "$ROOT/Resources/AppIcon.icon" --compile "$STAGE/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 26.0 --target-device mac --output-partial-info-plist "$CACHE/icon.plist" > "$CACHE/icon.log" 2>&1 \
  || { cat "$CACHE/icon.log"; exit 1; }

echo "› Signing"
# A real certificate keeps Keychain access and permissions across rebuilds.
IDENTITY="${VIEBVIEW_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}' || true)}"
codesign --force --sign "${IDENTITY:--}" --options runtime "$STAGE"

if [[ "${1:-}" == "--test" ]]; then
  rm -rf "$CACHE/test"; mkdir -p "$CACHE/test"; mv "$STAGE" "$CACHE/test/viebView.app"; rm -rf "$CACHE/stage"
  echo "✓ $CACHE/test/viebView.app"
  exit 0
fi

# Never in the middle of a film: waits until nothing has played for a quarter of a minute, for up to three hours.
quiet=0
for _ in {1..2160}; do
  if pmset -g assertions | grep -qE "\((viebView|GlassFin)\).*coremedia"; then (( quiet == 0 )) || quiet=0; else quiet=$((quiet + 1)); fi
  (( quiet >= 3 )) && break
  sleep 5
done
(( quiet >= 3 )) || { echo "✗ Still playing: not installed. The new one is in $STAGE"; exit 1; }

# Quit a running copy politely, so it can save where you are.
if pgrep -xq "viebView|GlassFin"; then
  osascript -e 'tell application id "app.glassfin.GlassFin" to quit' >/dev/null 2>&1 || true
  for _ in {1..20}; do pgrep -xq "viebView|GlassFin" || break; sleep 0.2; done
fi
rm -rf "$APP"
mv "$STAGE" "$APP"
# The same app under the name it had until 1.17: two with one identifier get in each other's way.
FORMER="${APP:h}/GlassFin.app"
if [[ "$(defaults read "$FORMER/Contents/Info" CFBundleIdentifier 2>/dev/null)" == app.glassfin.GlassFin ]]; then rm -rf "$FORMER"; fi
rm -rf "$CACHE/stage"
echo "✓ $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"
if [[ "${1:-}" == "--run" ]]; then open "$APP"; fi
