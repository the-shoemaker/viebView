#!/bin/zsh
# Runs the demo on the slim simulator and takes a picture: ios-shot.sh <out.png> <wait seconds> "<VIEBVIEW_SHOW steps>"
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
U="${VIEBVIEW_SIM:-7181BD57-6372-4936-BE51-0C8F31A1AD29}"
SIMCTL_CHILD_VIEBVIEW_SERVER=http://127.0.0.1:32410 SIMCTL_CHILD_VIEBVIEW_SHOW="$3" xcrun simctl launch --terminate-running-process "$U" app.glassfin.GlassFin > /dev/null
sleep "$2"
xcrun simctl io "$U" screenshot "$1" > /dev/null 2>&1
echo "$1"
