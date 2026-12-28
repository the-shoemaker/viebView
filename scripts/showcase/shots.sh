#!/bin/zsh
# The pictures for the README and the website, from a test build with the showcase library: scripts/showcase/shots.sh <folder> [en|de]
# The app stays behind all other windows, without sound, and has an identifier of its own, so nothing of the real one is touched.
#   Before it: scripts/build.sh --test and scripts/showcase/fetch.py
set -euo pipefail
OUT="${1:?folder for the pictures}"; L="${2:-en}"; mkdir -p "$OUT"; OUT="${OUT:A}"
HERE="${0:A:h}"; CACHE="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}"; PORT="${VIEBVIEW_PORT:-32410}"
DEMO="$CACHE/shots/viebView.app"; rm -rf "$CACHE/shots"; mkdir -p "$CACHE/shots"; cp -Rc "$CACHE/test/viebView.app" "$DEMO"
plutil -replace CFBundleIdentifier -string ch.nsbmedia.viebview.demo "$DEMO/Contents/Info.plist"
codesign --force --options runtime -s "$(security find-identity -v -p codesigning | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}')" "$DEMO" 2>/dev/null
VIEBVIEW_LANGUAGE="$L" python3 "$HERE/serve.py" "$PORT" >/dev/null 2>&1 & SERVER=$!
trap 'kill $SERVER 2>/dev/null' EXIT; sleep 3
take() { VIEBVIEW_SERVER="http://127.0.0.1:$PORT" VIEBVIEW_NAMES="Home" VIEBVIEW_SHOW="size:1440:900 wait:5 $1 quit" "$DEMO/Contents/MacOS/viebView" -volume 0 -pretendsSeen YES -AppleLanguages "($L)" "${@:2}" >/dev/null 2>&1; }
# First what shows where you are, as playing changes it.
take "shot:$OUT/home.png library:1 wait:3 shot:$OUT/films.png item:300 wait:3 shot:$OUT/show.png"
take "shot:$OUT/home-light.png library:1 wait:3 shot:$OUT/films-light.png" -look light
take "play:105@334 wait:5 subs:$L chrome wait:0.8 shot:$OUT/player.png panel:settings wait:1.2 popshot:$OUT/panel.png chrome drawer:chapters wait:1.2 shot:$OUT/chapters.png"
take "play:105@341 wait:3 mini wait:1 library:1 wait:3 shot:$OUT/mini.png"
take "play:101@72 wait:4 chrome wait:0.6 shot:$OUT/spring.png"
ls "$OUT"
