#!/bin/sh
# WalkerRec: compiles the decoders and the MP3 encoder (C) into objects that Free Pascal links into
# the program (no DLL): win64 - x86_64-w64-mingw32-gcc, linux64 - gcc (for the tests).
#
#   WalkerRec/codecs/build_codecs.sh [win64|linux64]
#
# Result: codecs/<target>/*.o. The objects for win64 are kept in the repository, so that the
# program builds in Lazarus on Windows without a C compiler.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
TARGET=${1:-win64}
case $TARGET in
  win64) CC=x86_64-w64-mingw32-gcc ;;
  linux64) CC=gcc ;;
  *) echo "target: win64 or linux64"; exit 1 ;;
esac
OUT="$HERE/$TARGET"
mkdir -p "$OUT"
rm -f "$OUT"/*.o
# -fno-stack-protector, -fno-asynchronous-unwind-tables, -fno-math-errno: nothing from libgcc or
# the C library beyond what ccrt.pas gives; NDEBUG: assert off.
FLAGS="-O2 -fno-stack-protector -fno-asynchronous-unwind-tables -fno-math-errno -fno-ident \
  -fno-common -fsigned-char -funroll-loops -DNDEBUG -DSHINE_NO_ENVIRONMENT -w"
# -mcmodel=small: no .refptr sections (COMDAT), which the linker of Free Pascal 3.2.2 does not take
if [ $TARGET = win64 ]; then FLAGS="$FLAGS -mcmodel=small"; fi
if [ $TARGET = linux64 ]; then FLAGS="$FLAGS -fno-pic -fno-pie -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0"; fi
cd "$HERE"
$CC $FLAGS -c wcglue.c -o "$OUT/wcglue.o"
for src in bitstream huffman kernels kernels_arm kernels_x86 l3bitstream l3loop l3mdct info \
           l3subband layer3 resample reservoir tables precomputed_tables psy; do
  $CC $FLAGS -c shine/$src.c -o "$OUT/shine_$src.o"
done
ls "$OUT"
