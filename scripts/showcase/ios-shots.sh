#!/bin/zsh
# Pictures for the App Store: scripts/showcase/ios-shots.sh <simulator> <folder> <en|de> '<name>|<steps>|<seconds>[|turned]'…
# Needs scripts/build-ios.sh (a simulator build) and the showcase library running: VIEBVIEW_LANGUAGE=de python3 scripts/showcase/serve.py
#   LOOK=light          instead of dark
#   DISPLAYS="1 2"      an iPhone Duo's displays, as simctl numbers them
#   SIZE=669x951        in a window of that size, for the Duo's inner display (devicectl appResize)
#   KEEP=1              leaves the simulator on
set -uo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
U=$1 O=$2 L=$3; shift 3; mkdir -p "$O"; ID=ch.nsbmedia.viebview; R=en_US; [[ $L == de ]] && R=de_CH
APP="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}/ios/derived/Build/Products/Debug-iphonesimulator/viebView.app"
xcrun simctl boot $U 2>/dev/null; xcrun simctl bootstatus $U -b >/dev/null
xcrun simctl status_bar $U override --time 9:41 --batteryState discharging --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null
xcrun simctl ui $U appearance ${LOOK:-dark}
xcrun simctl install $U "$APP"
for one in "$@"; do p=("${(@s:|:)one}")
  xcrun simctl terminate $U $ID 2>/dev/null
  [[ "${4:-}${p[4]:-}" == *turned* ]] && T=ll || T=p; xcrun devicectl device orientation set --device $U $T -q >/dev/null 2>&1; sleep 1
  SIMCTL_CHILD_VIEBVIEW_SERVER=http://127.0.0.1:${VIEBVIEW_PORT:-32410} SIMCTL_CHILD_VIEBVIEW_NAMES="Home" SIMCTL_CHILD_VIEBVIEW_SHOW="$p[2]" \
    xcrun simctl launch $U $ID -volume 0 -look ${LOOK:-dark} -pretendsSeen YES -AppleLanguages "($L)" -AppleLocale $R ${=EXTRA:-} >/dev/null
  if [[ -n "${SIZE:-}" ]]; then (sleep 7; xcrun devicectl device appResize start --device $U --preferred-size $SIZE >"$O/resize.log" 2>&1 </dev/null) & fi
  sleep $p[3]
  if [[ -n "${DISPLAYS:-}" ]]; then for d in ${=DISPLAYS}; do xcrun simctl io $U screenshot --display=$d "$O/$p[1]-$d.png" >/dev/null 2>&1; done
  else xcrun simctl io $U screenshot "$O/$p[1].png" >/dev/null 2>&1; fi
  echo "$p[1]"; [[ -z "${SIZE:-}" ]] || { pkill -INT -f "appResize start --device $U"; sleep 1; }
done
xcrun simctl terminate $U $ID 2>/dev/null; [[ -n "${KEEP:-}" ]] || xcrun simctl shutdown $U
