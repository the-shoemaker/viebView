#!/bin/zsh
# Test videos for the mock server, in ~/Library/Caches/viebView-build/mock. Needs Homebrew ffmpeg.
set -e
OUT=${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}/mock
mkdir -p $OUT; cd $OUT
q() { ffmpeg -v error -y "$@"; }
# Moving pictures from the mock server's backdrops (run the server once first): one picture per minute, slowly drifting, with a little grain.
# Without them, plain gradients. Prints the input arguments and the filter for one video, as "args|filter".
# The pictures come after all other inputs, from input number `first` on.
scenes() { # first width height rate seconds ids...
  local first=$1 w=$2 h=$3 r=$4 t=$5; shift 5
  if [[ ! -f art/backdrop_$1.jpg ]]; then
    print -r -- "-f lavfi -i gradients=s=${w}x${h}:r=$r:n=3:speed=0.01|[$first:v]null[v]"; return
  fi
  local args="" filter="" n=0
  for id in "$@"; do
    args+="-loop 1 -framerate $r -t $t -i art/backdrop_$id.jpg "
    filter+="[$((first+n)):v]scale=$((w*11/10)):$((h*11/10)),crop=$w:$h:x='$((w/20))+$((w/20))*sin(t/9)':y='$((h/20))+$((h/20))*cos(t/11)',setsar=1[s$n];"
    n=$((n+1))
  done
  for i in $(seq 0 $((n-1))); do filter+="[s$i]"; done
  print -r -- "$args|${filter}concat=n=$n:v=1:a=0,noise=alls=5:allf=t+u,format=yuv420p[v]"
}
srt() { # name lang lines...
  local f=$1; shift; : > $f; local n=1 t=2
  for line in "$@"; do printf '%d\n00:%02d:%02d,000 --> 00:%02d:%02d,500\n%s\n\n' $n $((t/60)) $((t%60)) $(((t+3)/60)) $(((t+3)%60)) "$line" >> $f; n=$((n+1)); t=$((t+7)); done
}
if [[ ! -f film.mkv ]]; then
  lines_en=("Where were you last night?" "<i>Somewhere the lights don't reach.</i>" "We should go before the tide turns." "You always say that." "This time I mean it." "Then let's go.")
  lines_de=("Wo warst du letzte Nacht?" "<i>Irgendwo, wo das Licht nicht hinkommt.</i>" "Wir sollten gehen, bevor die Flut kommt." "Das sagst du immer." "Diesmal meine ich es ernst." "Dann lass uns gehen.")
  lines_fr=("Où étais-tu hier soir ?" "Quelque part où la lumière n'arrive pas." "On devrait partir avant la marée." "Tu dis toujours ça." "Cette fois, c'est vrai." "Alors allons-y.")
  srt en.srt "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}" "${lines_en[@]}"
  srt de.srt "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}" "${lines_de[@]}"
  srt fr.srt "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}" "${lines_fr[@]}"
  printf '1\n00:00:09,000 --> 00:00:12,000\n[SIGN: NORTH HARBOUR]\n\n2\n00:01:30,000 --> 00:01:33,000\n[LETTER: Meet me at dawn]\n' > forced.srt
  printf ';FFMETADATA1\n' > chapters.txt
  i=0; for name in "Opening" "The Harbour" "Night Crossing" "Lanterns" "Dawn" "Credits"; do
    printf '[CHAPTER]\nTIMEBASE=1/1000\nSTART=%d\nEND=%d\ntitle=%s\n' $((i*60000)) $(((i+1)*60000)) "$name" >> chapters.txt; i=$((i+1)); done
  # 6 minutes of 1080p H.264 at a steady 8 Mbit/s (filler keeps the rate honest for network tests).
  local -a scene; scene=("${(@s:|:)$(scenes 8 1920 1080 24 60 101 103 104 106 108 110)}")
  q -f lavfi -i "aevalsrc=0.1*sin(2*PI*220*t)+0.25*sin(2*PI*1000*t)*lt(mod(t\,1)\,0.03)|0.1*sin(2*PI*220*t)|0.1*sin(2*PI*330*t)|0.05*sin(2*PI*55*t)|0.05*sin(2*PI*440*t)|0.05*sin(2*PI*550*t):s=48000:c=5.1(side)" \
    -f lavfi -i "aevalsrc=0.12*sin(2*PI*300*t)+0.25*sin(2*PI*1000*t)*lt(mod(t\,1)\,0.03):s=48000" \
    -f lavfi -i "aevalsrc=0.12*sin(2*PI*370*t):s=48000" \
    -i en.srt -i de.srt -i forced.srt -i fr.srt -i chapters.txt ${(z)scene[1]} -filter_complex "${scene[2]}" -t 360 \
    -map "[v]" -map 0 -map 1 -map 2 -map 3 -map 4 -map 5 -map 6 -map_metadata 7 -map_chapters 7 \
    -c:v libx264 -preset veryfast -g 48 -b:v 8M -minrate 8M -maxrate 8M -bufsize 8M -x264-params nal-hrd=cbr \
    -c:a:0 ac3 -b:a:0 448k -c:a:1 aac -ac:a:1 2 -c:a:2 aac -ac:a:2 2 -c:s srt \
    -metadata:s:a:0 language=eng -metadata:s:a:0 title="English 5.1" -metadata:s:a:1 language=ger -metadata:s:a:2 language=fre \
    -metadata:s:s:0 language=eng -metadata:s:s:1 language=ger -metadata:s:s:2 language=eng -disposition:s:2 forced -metadata:s:s:2 title="Forced" -metadata:s:s:3 language=fre \
    film.mkv
fi
if [[ ! -f hdr.mp4 ]]; then
  q -f lavfi -i "gradients=s=3840x2160:r=24:c0=0x0a1a40:c1=0xff7b00:c2=0x00c2a8:n=3:speed=0.02:type=spiral" \
    -f lavfi -i "aevalsrc=0.1*sin(2*PI*260*t)|0.1*sin(2*PI*260*t)|0.1*sin(2*PI*330*t)|0.05*sin(2*PI*55*t)|0.05*sin(2*PI*440*t)|0.05*sin(2*PI*550*t):s=48000:c=5.1(side)" -t 120 \
    -c:v libx265 -preset ultrafast -b:v 20M -pix_fmt yuv420p10le -tag:v hvc1 \
    -x265-params "hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400:log-level=error" \
    -c:a eac3 -b:a 640k -metadata:s:a:0 language=eng -movflags +faststart hdr.mp4
fi
if [[ ! -f episode.mp4 ]]; then
  local -a scene; scene=("${(@s:|:)$(scenes 4 1280 720 25 60 112 114 116)}")
  q -f lavfi -i "aevalsrc=0.12*sin(2*PI*240*t)+0.25*sin(2*PI*1000*t)*lt(mod(t\,1)\,0.03):s=48000" \
    -f lavfi -i "aevalsrc=0.12*sin(2*PI*280*t):s=48000" -i en.srt -i de.srt ${(z)scene[1]} -filter_complex "${scene[2]}" -t 180 \
    -map "[v]" -map 0 -map 1 -map 2 -map 3 -c:v libx264 -preset veryfast -g 50 -b:v 3M -maxrate 3500k -bufsize 6M -c:a aac -b:a 160k -c:s mov_text \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=ger -metadata:s:s:0 language=eng -metadata:s:s:1 language=ger -movflags +faststart episode.mp4
fi
if [[ ! -f anime.mkv ]]; then
  # Japanese audio only: subtitles should come on by themselves.
  local -a scene; scene=("${(@s:|:)$(scenes 3 1920 1080 24 75 118 120)}")
  q -f lavfi -i "aevalsrc=0.12*sin(2*PI*350*t):s=48000" -i en.srt -i de.srt ${(z)scene[1]} -filter_complex "${scene[2]}" -t 150 \
    -map "[v]" -map 0 -map 1 -map 2 -c:v libx264 -preset veryfast -g 48 -b:v 4M -c:a aac -b:a 160k -c:s ass \
    -metadata:s:a:0 language=jpn -metadata:s:s:0 language=eng -metadata:s:s:1 language=ger anime.mkv
fi
if [[ ! -f old.avi ]]; then
  # MPEG-4 Part 2: the Mac can't decode it, the server has to convert.
  local -a scene; scene=("${(@s:|:)$(scenes 1 720 400 25 90 122)}")
  q -f lavfi -i "aevalsrc=0.12*sin(2*PI*200*t):s=44100" ${(z)scene[1]} -filter_complex "${scene[2]}" -t 90 \
    -map "[v]" -map 0 -c:v mpeg4 -q:v 4 -c:a libmp3lame -b:a 128k old.avi
fi
# Scrub pictures (BIF) are made by the mock server when asked.
/bin/ls -la $OUT
