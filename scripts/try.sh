#!/bin/zsh
# Puts the newest state on your own devices to try, before any release. Nothing becomes public.
#
#   scripts/try.sh          the Mac and the iPhone
#   scripts/try.sh mac      a copy as for a release, signed and notarized by the release Mac, into /Applications
#   scripts/try.sh iphone   VIEBVIEW_IOS_ID names the identifier of the copy that's on it, if it's another one
#
# On the Mac it waits while a film is playing, and opens the app again if it was open.
set -euo pipefail
ROOT="${0:A:h:h}"; CACHE="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}"
AR="${APPLE_RELEASE:-$HOME/.claude/skills/apple-release/scripts/apple-release}"
WHAT="${1:-all}"

if [[ "$WHAT" == all || "$WHAT" == mac ]]; then
  "$ROOT/scripts/build.sh" --release
  OUT="$CACHE/try"; rm -rf "$OUT"; mkdir -p "$OUT/app"
  # Signed with a development certificate, macOS would ask for the password for every sign-in it keeps.
  "$AR" notarize "$CACHE/release/viebView.app" --out "$OUT"
  ditto -x -k "$OUT"/*.zip "$OUT/app"; NEW="$OUT/app/viebView.app"
  spctl --assess --type execute "$NEW" || { echo "✗ macOS wouldn't open it: $NEW"; exit 1; }
  APP=/Applications/viebView.app; quiet=0; pid() { pgrep -f "^$APP/Contents/MacOS/viebView" | head -1 }
  playing() { local p="$(pid)"; [[ -n "$p" ]] && pmset -g assertions | grep -E "pid $p\(" | grep -q coremedia }
  for _ in {1..2160}; do
    if playing; then quiet=0; else quiet=$((quiet + 1)); fi
    (( quiet >= 3 )) && break
    sleep 5
  done
  (( quiet >= 3 )) || { echo "✗ Still playing: not installed. The new one is $NEW"; exit 1; }
  open=0
  if [[ -n "$(pid)" ]]; then
    open=1; osascript -e 'tell application id "ch.nsbmedia.viebview" to quit' >/dev/null 2>&1 || true
    for _ in {1..50}; do [[ -n "$(pid)" ]] || break; sleep 0.2; done
    [[ -z "$(pid)" ]] || { echo "✗ viebView didn't quit: not installed. The new one is $NEW"; exit 1; }
  fi
  # The one before stays in the cache, to go back to.
  if [[ -d "$APP" ]]; then rm -rf "$CACHE/before"; mkdir -p "$CACHE/before"; mv "$APP" "$CACHE/before/viebView.app"; fi
  ditto "$NEW" "$APP"
  (( open == 0 )) || open -g "$APP"
  echo "✓ $APP, $(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
fi
if [[ "$WHAT" == all || "$WHAT" == iphone ]]; then "$ROOT/scripts/build-ios.sh" --install; fi
