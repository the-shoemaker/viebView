#!/bin/zsh
# Builds a small, static FFmpeg (LGPL) outside the project folder: demuxers for every usual container,
# audio and subtitle decoders, and a writer for Matroska (downloads the server made smaller). Most video is decoded by the device's own hardware;
# the decoders here are for what it can't do: older formats, and television's interlaced pictures, which bwdif makes whole.
#   scripts/build-ffmpeg.sh [macos|iphoneos|iphonesimulator]
set -euo pipefail

VERSION="9.1"
SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
CACHE="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}"
PLATFORM="${1:-macos}"
case "$PLATFORM" in
  macos) OUT="$CACHE/ffmpeg"; FLAGS="-mmacosx-version-min=26.0"; CROSS=(--cc=clang); export MACOSX_DEPLOYMENT_TARGET=26.0 ;;
  iphoneos) OUT="$CACHE/ffmpeg-$PLATFORM"; FLAGS="-miphoneos-version-min=26.0" ;;
  iphonesimulator) OUT="$CACHE/ffmpeg-$PLATFORM"; FLAGS="-mios-simulator-version-min=26.0" ;;
  *) echo "Unknown platform $PLATFORM"; exit 1 ;;
esac
if [[ "$PLATFORM" != macos ]]; then
  FLAGS="-arch arm64 -isysroot $(xcrun --sdk "$PLATFORM" --show-sdk-path) $FLAGS"
  CROSS=(--enable-cross-compile --target-os=darwin --cc="$(xcrun --sdk "$PLATFORM" -f clang)")
fi
STAMP="$OUT/.built-$VERSION-8"
[[ -f "$STAMP" ]] && exit 0

SRC="$CACHE/ffmpeg-src/$PLATFORM"
mkdir -p "$CACHE/ffmpeg-src"
HERE="${0:A:h}"
cd "$CACHE/ffmpeg-src"
TARBALL="ffmpeg-$VERSION.tar.xz"
if ! echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "› Downloading FFmpeg $VERSION"
  curl -fsSL -o "$TARBALL" "https://ffmpeg.org/releases/$TARBALL"
  echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null || { echo "✗ FFmpeg checksum mismatch"; exit 1; }
fi
rm -rf "$SRC" "$OUT"
mkdir -p "$SRC"
tar xf "$TARBALL" -C "$SRC" --strip-components 1
cd "$SRC"

zsh "$HERE/build-dav1d.sh" "$OUT" "$([[ "$PLATFORM" == macos ]] && echo clang || xcrun --sdk "$PLATFORM" -f clang)" "$FLAGS"
# All the configuration below asks of pkg-config is where dav1d lies.
cat > "$SRC/pkg-config" <<PC
#!/bin/sh
case "\$*" in *--cflags*) echo "-I$OUT/include" ;; *--libs*) echo "-L$OUT/lib -ldav1d" ;; *--version*|*--modversion*) echo 1.5.5 ;; esac
PC
chmod +x "$SRC/pkg-config"

DEMUXERS=(matroska mov mpegts mpegtsraw avi flv ogg asf mpegps h264 hevc aac ac3 eac3 dts truehd flac mp3 wav srt ass webvtt subviewer microdvd sup vobsub
  rm dv mxf wtv m4v mpegvideo vc1 ivf)
DECODERS=(aac aac_latm ac3 eac3 dca truehd mlp flac opus vorbis mp3float mp2float mp1float alac 'pcm_*' adpcm_ms adpcm_ima_wav adpcm_ima_qt amrnb amrwb wmav1 wmav2 wmapro
  ass ssa subrip srt webvtt movtext text pgssub dvdsub dvbsub xsub microdvd subviewer cook ra_144 ra_288 sipr
  h264 hevc mpeg1video mpeg2video mpeg4 msmpeg4v1 msmpeg4v2 msmpeg4v3 h263 flv vc1 wmv1 wmv2 wmv3 vp6 vp6f vp6a vp8 vp9
  theora prores dnxhd mjpeg dvvideo rv30 rv40 svq3 ffv1 libdav1d)
PARSERS=(h264 hevc av1 vp8 vp9 h263 mjpeg dnxhd rv34 mpeg4video mpegvideo vc1 aac aac_latm ac3 dca mlp mpegaudio opus vorbis flac dvdsub dvbsub)
BSFS=(extract_extradata h264_mp4toannexb hevc_mp4toannexb aac_adtstoasc)
MUXERS=(matroska)

echo "› Building FFmpeg for $PLATFORM (files, sound, subtitles and older video)"
./configure --prefix="$OUT" "${CROSS[@]}" --arch=arm64 --extra-cflags="$FLAGS" --extra-ldflags="$FLAGS" \
  --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network \
  --enable-zlib --enable-bzlib --enable-libdav1d --pkg-config="$SRC/pkg-config" \
  --disable-avdevice --disable-swscale --enable-static --disable-shared --enable-pic --disable-debug \
  --enable-demuxer="${(j:,:)DEMUXERS}" --enable-decoder="${(j:,:)DECODERS}" --enable-parser="${(j:,:)PARSERS}" \
  --enable-bsf="${(j:,:)BSFS}" --enable-muxer="${(j:,:)MUXERS}" --enable-filter=bwdif,buffer,buffersink --enable-protocol=file \
  > "$CACHE/ffmpeg-configure-$PLATFORM.log" 2>&1 || { tail -20 "$CACHE/ffmpeg-configure-$PLATFORM.log"; exit 1; }
# A name it doesn't know is left out without a word: that's how Blu-ray subtitles and those in MP4s were missing for long.
for pair in DEMUXER DECODER PARSER BSF MUXER; do
  for name in ${(P)${:-${pair}S}}; do
    [[ "$name" == *'*'* ]] || grep -q "^#define CONFIG_${(U)name}_$pair 1" config_components.h || { echo "✗ FFmpeg has no ${(L)pair} called $name"; exit 1; }
  done
done
make -j"$(sysctl -n hw.ncpu)" install > "$CACHE/ffmpeg-make-$PLATFORM.log" 2>&1 || { tail -30 "$CACHE/ffmpeg-make-$PLATFORM.log"; exit 1; }
cd .. && rm -rf "$SRC"
touch "$STAMP"
echo "✓ FFmpeg $VERSION ($PLATFORM)"
