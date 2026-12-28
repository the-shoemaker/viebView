#!/bin/zsh
# Pictures for the App Store: scripts/showcase/ios-shots.sh <simulator> <folder> <en|de> '<name>|<steps>|<seconds>[|turned]'…
# The picture is taken when the steps are done, however busy the Mac is, and after that many seconds at the latest.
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
# The status bar's date is in the device's language, and on an iPad apps fill the screen instead of standing in a window. Both only count after a restart.
set_() { [[ "$(xcrun simctl spawn $U defaults read $1 $2 2>/dev/null | tr -d ' \n')" == "$3" ]] || { xcrun simctl spawn $U defaults write $1 $2 "${@:4}"; CHANGED=1; }; }
CHANGED=; set_ -g AppleLocale $R -string $R; set_ -g AppleLanguages "(\"${R/_/-}\")" -array ${R/_/-}
if xcrun simctl list devices | grep $U | grep -q iPad; then for key in SBMedusaMultitaskingEnabled SBChamoisWindowingEnabled; do set_ com.apple.springboard $key 0 -bool false; done; fi
if [[ -n "$CHANGED" ]]; then xcrun simctl shutdown $U; xcrun simctl boot $U; xcrun simctl bootstatus $U -b >/dev/null; sleep 10; fi
# A simulator that has just started keeps the Mac busy for minutes. Taken then, half of the pictures aren't there yet.
for i in {1..60}; do l=$(sysctl -n vm.loadavg | cut -d' ' -f2); (( ${l%.*} < 2 * $(sysctl -n hw.ncpu) )) && break; sleep 5; done
xcrun simctl status_bar $U override --time 9:41 --batteryState discharging --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null
xcrun simctl ui $U appearance ${LOOK:-dark}
xcrun simctl install $U "$APP"
for one in "$@"; do p=("${(@s:|:)one}"); W=/tmp/viebview-shot-$$; rm -f $W.want
  xcrun simctl terminate $U $ID 2>/dev/null
  [[ "${4:-}${p[4]:-}" == *turned* ]] && T=ll || T=p; xcrun devicectl device orientation set --device $U $T -q >/dev/null 2>&1; sleep 1
  # Just started or installed, a simulator turns the first launches down.
  for try in {1..12}; do SIMCTL_CHILD_VIEBVIEW_SERVER=http://127.0.0.1:${VIEBVIEW_PORT:-32410} SIMCTL_CHILD_VIEBVIEW_NAMES="Home" SIMCTL_CHILD_VIEBVIEW_SHOW="$p[2] shot:$W" \
    xcrun simctl launch $U $ID -volume 0 -look ${LOOK:-dark} -pretendsSeen YES -AppleLanguages "($L)" -AppleLocale $R ${=EXTRA:-} >/dev/null 2>&1 && break; sleep 5; done
  if [[ -n "${SIZE:-}" ]]; then (sleep 7; xcrun devicectl device appResize start --device $U --preferred-size $SIZE >"$O/resize.log" 2>&1 </dev/null) & fi
  for i in {1..$((p[3] * 5))}; do [[ -e $W.want ]] && break; sleep 0.2; done; [[ -e $W.want ]] || echo "  $p[1]: not done after $p[3] s"
  if [[ -n "${DISPLAYS:-}" ]]; then for d in ${=DISPLAYS}; do xcrun simctl io $U screenshot --display=$d "$O/$p[1]-$d.png" >/dev/null 2>&1; done
  else xcrun simctl io $U screenshot "$O/$p[1].png" >/dev/null 2>&1; fi
  rm -f $W.want; echo "$p[1]"; [[ -z "${SIZE:-}" ]] || { pkill -INT -f "appResize start --device $U"; sleep 1; }
done
xcrun simctl terminate $U $ID 2>/dev/null; [[ -n "${KEEP:-}" ]] || xcrun simctl shutdown $U
