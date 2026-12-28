#!/bin/zsh
# Builds the iPhone and iPad app for the App Store, on the release Mac and always from the pushed commit.
#
#   scripts/release-ios.sh            only looks whether it builds
#   scripts/release-ios.sh --upload   signs it and sends it to App Store Connect. It's in TestFlight then, not in the App Store
#
# The version is the newest entry in Sources/viebView/App/Releases.swift, the build number is the date and time.
# The store page's texts and pictures: design/store. Certificates and keys stay on the release Mac.
set -euo pipefail
cd "${0:A:h:h}"
AR="${APPLE_RELEASE:-$HOME/.claude/skills/apple-release/scripts/apple-release}"
fail() { echo "✗ $*" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || fail "There are changes that aren't committed"
git fetch -q origin
COMMIT="$(git rev-parse HEAD)"
git branch -r --contains "$COMMIT" | grep -q origin/ || fail "This commit isn't pushed"
VERSION="$(sed -nE 's/.*Release\(version: "([^"]+)".*/\1/p' Sources/viebView/App/Releases.swift | head -1)"
[[ "${1:-}" == --upload ]] && ACTION=--upload || ACTION=--check
"$AR" appstore --repo the-shoemaker/viebView --ref "$COMMIT" --platform ios $ACTION --config Release \
  --pre 'VIEBVIEW_BUILD_CACHE="$PWD/build-cache" scripts/build-ios.sh --project' --container build-cache/ios/viebView.xcodeproj --scheme viebView \
  --set "MARKETING_VERSION=$VERSION" --set "CURRENT_PROJECT_VERSION=$(date +%Y%m%d.%H%M)"
