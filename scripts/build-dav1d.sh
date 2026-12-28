#!/bin/zsh
# Builds dav1d (BSD), the AV1 decoder, for build-ffmpeg.sh: for devices whose hardware doesn't decode AV1 (before M3 and A17 Pro).
# Its own build needs Meson and Ninja; for one kind of processor with everything known, clang alone does it. The files are those of its src/meson.build.
#   scripts/build-dav1d.sh <where to> <clang> <flags>
set -euo pipefail
VERSION="1.5.5"
SHA256="ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e"
OUT="$1" CC="$2" FLAGS="$3"
CACHE="${VIEBVIEW_BUILD_CACHE:-$HOME/Library/Caches/viebView-build}"
mkdir -p "$CACHE/ffmpeg-src"; cd "$CACHE/ffmpeg-src"
TARBALL="dav1d-$VERSION.tar.xz"
if ! echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "› Downloading dav1d $VERSION"
  curl -fsSL -o "$TARBALL" "https://downloads.videolan.org/pub/videolan/dav1d/$VERSION/$TARBALL"
  echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null || { echo "✗ dav1d checksum mismatch"; exit 1; }
fi
SRC="$(mktemp -d "$CACHE/ffmpeg-src/dav1d.XXXXXX")"
tar xf "$TARBALL" -C "$SRC" --strip-components 1
cd "$SRC"
echo "#define DAV1D_VERSION \"$VERSION\"" > include/vcs_version.h
cat > config.h <<'CONFIG'
#define ARCH_AARCH64 1
#define ARCH_ARM 0
#define ARCH_X86 0
#define ARCH_X86_32 0
#define ARCH_X86_64 0
#define ARCH_PPC64LE 0
#define ARCH_RISCV 0
#define ARCH_RV32 0
#define ARCH_RV64 0
#define ARCH_LOONGARCH 0
#define ARCH_LOONGARCH32 0
#define ARCH_LOONGARCH64 0
#define ENDIANNESS_BIG 0
#define PREFIX 1
#define PIC 3
#define CONFIG_8BPC 1
#define CONFIG_16BPC 1
#define CONFIG_LOG 0
#define CONFIG_ASM_DEBUG 0
#define CONFIG_MACOS_KPERF 0
#define TRIM_DSP_FUNCTIONS 1
#define HAVE_ASM 1
#define HAVE_AS_FUNC 0
#define HAVE_AS_ARCH_DIRECTIVE 1
#define AS_ARCH_LEVEL armv8.2-a
#define HAVE_AS_ARCHEXT_DOTPROD_DIRECTIVE 1
#define HAVE_AS_ARCHEXT_I8MM_DIRECTIVE 1
#define HAVE_AS_ARCHEXT_SVE_DIRECTIVE 0
#define HAVE_AS_ARCHEXT_SVE2_DIRECTIVE 0
#define HAVE_DOTPROD 1
#define HAVE_I8MM 1
#define HAVE_SVE 0
#define HAVE_SVE2 0
#define HAVE_C11_GENERIC 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_SIGACTION 1
#define HAVE_POSIX_MEMALIGN 1
#define HAVE_MEMALIGN 0
#define HAVE_ALIGNED_ALLOC 1
#define HAVE_DLSYM 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define HAVE_IO_H 0
#define HAVE_PTHREAD_NP_H 0
#define HAVE_GETAUXVAL 0
#define HAVE_ELF_AUX_INFO 0
#define HAVE_PTHREAD_GETAFFINITY_NP 0
#define HAVE_PTHREAD_SETAFFINITY_NP 0
#define HAVE_PTHREAD_SETNAME_NP 1
#define HAVE_PTHREAD_SET_NAME_NP 0
CONFIG
PLAIN=(cdf cpu ctx data decode dequant_tables getbits intra_edge itx_1d lf_mask lib log mem msac obu pal picture qm ref refmvs scan tables thread_task warpmv wedge arm/cpu)
DEPTHS=(cdef_apply cdef fg_apply filmgrain ipred_prepare ipred itx lf_apply loopfilter looprestoration lr_apply mc recon)
ASM=(itx lf_mask looprestoration_common msac refmvs cdef filmgrain ipred loopfilter looprestoration mc mc_dotprod
  cdef16 filmgrain16 ipred16 itx16 loopfilter16 looprestoration16 mc16)
echo "› Building dav1d $VERSION (AV1)"
mkdir objects
COMPILE="$CC -c ${FLAGS} -O3 -std=c11 -DNDEBUG -D_DARWIN_C_SOURCE -fvisibility=hidden -fomit-frame-pointer -Wundef -Werror=undef -Werror=implicit-function-declaration -I. -Iinclude -Iinclude/dav1d -Isrc"
ALL=()
{
  one() { ALL+=("objects/$1.o"); printf 'objects/%s.o:\n\t@%s -o $@\n' "$1" "$2"; }
  for f in $PLAIN; do one "${f//\//_}" "$COMPILE src/$f.c"; done
  for f in $DEPTHS; do for d in 8 16; do one "${f}_$d" "$COMPILE -DBITDEPTH=$d src/${f}_tmpl.c"; done; done
  for f in $ASM; do one "asm_$f" "$CC -c ${FLAGS} -I. -Isrc -Iinclude src/arm/64/$f.S"; done
  echo "all: $ALL"
} > Makefile.own
make -f Makefile.own -j"$(sysctl -n hw.ncpu)" all > "$CACHE/dav1d-make.log" 2>&1 || { grep -m 20 error "$CACHE/dav1d-make.log" || tail -20 "$CACHE/dav1d-make.log"; exit 1; }
mkdir -p "$OUT/lib/pkgconfig" "$OUT/include/dav1d"
libtool -static -o "$OUT/lib/libdav1d.a" objects/*.o 2>/dev/null
cp include/dav1d/*.h "$OUT/include/dav1d/"
cat > "$OUT/lib/pkgconfig/dav1d.pc" <<PC
prefix=$OUT
Name: dav1d
Description: AV1 decoder
Version: $VERSION
Libs: -L$OUT/lib -ldav1d
Cflags: -I$OUT/include
PC
cd .. && rm -rf "$SRC"
echo "✓ dav1d $VERSION"
