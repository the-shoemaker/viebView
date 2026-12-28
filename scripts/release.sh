#!/bin/zsh
# Makes and publishes a release of the Mac app: notarized zip, update feed, sources of FFmpeg and dav1d, GitHub release, Homebrew.
#
#   scripts/release.sh             prepares everything in dist/<version> and stops. Nothing is public after it.
#   scripts/release.sh --publish   takes what was prepared for this commit and publishes it
#   scripts/release.sh --check     looks whether the published release can really be downloaded, updated to and installed
#
# The version is the newest entry in Sources/viebView/App/Releases.swift, and release-notes/<version>.md has to be there.
# Always built from the pushed commit, on the release Mac. Certificates and keys stay there.
set -euo pipefail
cd "${0:A:h:h}"
REPO=the-shoemaker/viebView; TAP=the-shoemaker/homebrew-tap; CASK=viebview
AR="${APPLE_RELEASE:-$HOME/.claude/skills/apple-release/scripts/apple-release}"
FEED="https://github.com/$REPO/releases/latest/download/appcast.xml"
fail() { echo "✗ $*" >&2; exit 1; }

VERSION="$(sed -nE 's/.*Release\(version: "([^"]+)".*/\1/p' Sources/viebView/App/Releases.swift | head -1)"
TAG="v$VERSION"; DIST="dist/$VERSION"; NOTES="release-notes/$VERSION.md"; ZIP="$DIST/viebView-$VERSION.zip"
[[ "$VERSION" == <->.<->.<-> ]] || fail "The version in Releases.swift reads '$VERSION'"
SECRET='BEGIN [A-Z ]*PRIVATE KEY|/Users/[a-z]+/'

published() { gh release view "$TAG" --repo "$REPO" --json isDraft --jq '.isDraft == false' 2>/dev/null | grep -q true; }

check() {
  local tmp; tmp="$(mktemp -d)"
  curl -fsSL "$FEED" -o "$tmp/appcast.xml" || fail "The feed can't be downloaded"
  grep -q "<sparkle:shortVersionString>$VERSION<" "$tmp/appcast.xml" || fail "The feed doesn't have $VERSION"
  curl -fsSL "https://github.com/$REPO/releases/latest/download/viebView.zip" -o "$tmp/a.zip" || fail "viebView.zip can't be downloaded"
  curl -fsSL "https://github.com/$REPO/releases/download/$TAG/viebView-$VERSION.zip" -o "$tmp/b.zip" || fail "The versioned zip can't be downloaded"
  cmp -s "$tmp/a.zip" "$tmp/b.zip" || fail "The two zips differ"
  mkdir "$tmp/app"; ditto -x -k "$tmp/a.zip" "$tmp/app"
  spctl --assess --type execute "$tmp/app/viebView.app" || fail "macOS wouldn't open the downloaded app"
  xcrun stapler validate -q "$tmp/app/viebView.app" || fail "The notarization isn't stapled"
  local sum; sum="$(shasum -a 256 "$tmp/b.zip" | cut -d' ' -f1)"
  gh api "repos/$TAP/contents/Casks/$CASK.rb" --jq .content | base64 -d | grep -q "$sum" || fail "Homebrew's file has another checksum"
  rm -rf "$tmp"
  echo "✓ $VERSION: feed, download, notarization and Homebrew's checksum are right"
  echo "  Still to do by hand: update an installed older version, and look at $("$AR" links --repo "$REPO" --cask "$CASK" 2>/dev/null | head -1)"
}
if [[ "${1:-}" == --check ]]; then check; exit 0; fi

[[ -s "$NOTES" ]] || fail "$NOTES is missing"
! grep -nE '—|–' "$NOTES" README.md || fail "Dashes in a public text"
[[ -z "$(git status --porcelain)" ]] || fail "There are changes that aren't committed"
git fetch -q origin
COMMIT="$(git rev-parse HEAD)"
[[ "$COMMIT" == "$(git rev-parse origin/main)" ]] || fail "This commit isn't origin/main. Push first"
! published || fail "$VERSION is already published"

if [[ "${1:-}" != --publish ]]; then
  ! git grep -nE "$SECRET" -- ':!scripts/release.sh' || fail "Looks like a secret or a home folder"
  rm -rf "$DIST"; mkdir -p "$DIST"
  "$AR" notarize --repo "$REPO" --ref "$COMMIT" \
    --build 'VIEBVIEW_BUILD_CACHE="$PWD/build-cache" scripts/build.sh --release' --app build-cache/release/viebView.app --out "$DIST"
  [[ -f "$ZIP" ]] || fail "$ZIP wasn't made"
  # Earlier releases stay in the feed. There's none before the first release.
  OLD=(); if curl -fsSL "$FEED" -o "$DIST/before.xml" 2>/dev/null; then OLD=(--feed "$DIST/before.xml"); else rm -f "$DIST/before.xml"; fi
  "$AR" appcast --zip "$ZIP" --repo "$REPO" --tag "$TAG" $OLD --notes "$NOTES" --out "$DIST"
  rm -f "$DIST/before.xml"
  cp "$ZIP" "$DIST/viebView.zip"   # the same name in every release, for links that always get the newest one
  # The LGPL asks for the source of what's in the app. The same files the build checks and uses.
  for one in ffmpeg dav1d; do
    v="$(sed -nE 's/^VERSION="(.*)"/\1/p' scripts/build-$one.sh)"; sum="$(sed -nE 's/^SHA256="(.*)"/\1/p' scripts/build-$one.sh)"; f="$one-$v.tar.xz"
    [[ $one == ffmpeg ]] && from="https://ffmpeg.org/releases/$f" || from="https://downloads.videolan.org/pub/videolan/dav1d/$v/$f"
    curl -fsSL "$from" -o "$DIST/$f"; echo "$sum  $DIST/$f" | shasum -a 256 -c - >/dev/null || fail "$f has the wrong checksum"
  done
  sed -e '1d' -e "s/__VERSION__/$VERSION/" -e "s/__SHA256__/$(shasum -a 256 "$ZIP" | cut -d' ' -f1)/" packaging/homebrew/$CASK.rb > "$DIST/$CASK.rb"
  print -r -- "$COMMIT" > "$DIST/commit"
  echo "✓ $VERSION is ready in $DIST. Nothing is public yet: scripts/release.sh --publish"
  exit 0
fi

[[ -f "$DIST/commit" && "$(<$DIST/commit)" == "$COMMIT" ]] || fail "Nothing is prepared for this commit. Run scripts/release.sh first"
[[ "$(gh repo view "$REPO" --json visibility --jq .visibility)" == PUBLIC ]] || fail "$REPO is private. Nobody could download a release or an update from it"
echo "› GitHub release $TAG"
# A draft left from an attempt that failed.
if gh release view "$TAG" --repo "$REPO" --json isDraft --jq .isDraft 2>/dev/null | grep -q true; then gh release delete "$TAG" --repo "$REPO" --yes; fi
# A draft first: the feed must never name files that aren't there yet.
gh release create "$TAG" "$ZIP" "$DIST/viebView.zip" "$DIST/appcast.xml" "$DIST"/*.tar.xz --repo "$REPO" --draft \
  --target "$COMMIT" --title "viebView $VERSION" --notes-file "$NOTES"
gh release edit "$TAG" --repo "$REPO" --draft=false --latest

echo "› Homebrew"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
gh repo clone "$TAP" "$TMP/tap" -- -q --depth 1
cp "$DIST/$CASK.rb" "$TMP/tap/Casks/$CASK.rb"
grep -q "\`$CASK\`" "$TMP/tap/README.md" || sed -i '' "/^| \[EyeDrop\]/a\\
| [viebView](https://github.com/$REPO) | \`$CASK\` | films and shows on your own server |
" "$TMP/tap/README.md"
git -C "$TMP/tap" add -A
git -C "$TMP/tap" -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" commit -qm "$CASK $VERSION"
git -C "$TMP/tap" -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -q
git fetch -q --tags origin
sleep 5; check
