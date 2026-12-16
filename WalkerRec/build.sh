#!/bin/sh
# WalkerRec: builds WalkerRec.exe (Windows 64) with Free Pascal and the sources of the LCL of
# Lazarus - without lazbuild (the packages of FPC and of Lazarus are
# compiled from their sources). The codecs are the objects of codecs/win64 (C, already compiled:
# codecs/build_codecs.sh win64 makes them again).
#
#   WalkerRec/build.sh
#
# Needs (Debian/Ubuntu): fpc-3.2.2, fpc-source-3.2.2, fp-units-win-rtl-3.2.2, lazarus-src-3.0,
# mingw-w64 (windres; x86_64-w64-mingw32-gcc only to compile the codecs again).
# Result: dist/win64/WalkerRec.exe
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
FPCSRC=${FPCSRC:-/usr/share/fpcsrc/3.2.2}
LAZ=${LAZARUS:-/usr/lib/lazarus/3.0}
WORK=${WORK:-/tmp/walkerrec_build}
OUT=${OUT:-$ROOT/dist/win64}
mkdir -p "$WORK/units" "$OUT"

if [ "$1" = "--codecs" ] || [ ! -f "$HERE/codecs/win64/wcglue.o" ]; then
  "$HERE/codecs/build_codecs.sh" win64
fi

CFG="$WORK/paths.cfg"
: > "$WORK/dirs.txt"
for package in fcl-base fcl-extra fcl-image fcl-json fcl-net fcl-process fcl-registry fcl-res fcl-web fcl-xml fcl-passrc hash openssl pasjpeg paszlib regexpr winunits-base winunits-jedi chm; do
  find "$FPCSRC/packages/$package" -type d -path "*/src*" | grep -v -E "/(unix|linux|bsd|darwin|amiga|aros|morphos|os2|emx|go32v2|msdos|netware|netwlibc|wince|beos|haiku|amicommon|android|macos|nativent|wasi|embedded|palmos|symbian|atari|freebsd|openbsd|netbsd|solaris|aix|dragonfly|qnx|jvm|java|osx|ios)(/|$)" | grep -v -E "/(examples|tests|test)(/|$)" >> "$WORK/dirs.txt"
done
{ grep -E "/win(64)?$|/windows$" "$WORK/dirs.txt"; grep -v -E "/win(64)?$|/windows$" "$WORK/dirs.txt"; } > "$WORK/dirs2.txt"
{ sed 's|^|-Fu|' "$WORK/dirs2.txt"; sed 's|^|-Fi|' "$WORK/dirs2.txt"; } > "$CFG"
cat >> "$CFG" <<EOF2
-dLCL
-dLCLwin32
-Fu$LAZ/lcl/interfaces/win32
-Fi$LAZ/lcl/interfaces/win32
-Fu$LAZ/lcl
-Fi$LAZ/lcl/include
-Fu$LAZ/lcl/widgetset
-Fu$LAZ/lcl/forms
-Fu$LAZ/components/lazutils
-Fi$LAZ/components/lazutils
-Fu$LAZ/components/freetype
-Fu$LAZ/components/turbopower_ipro
-Fi$LAZ/components/turbopower_ipro
-Fu$LAZ/components/lazcontrols
EOF2

cd "$HERE"
# the icon and the manifest: walkerrec_res.res (kept in the repository for Lazarus on Windows)
x86_64-w64-mingw32-windres -O res -o walkerrec_res.res walkerrec.rc 2>/dev/null || \
  i686-w64-mingw32-windres -O res -o walkerrec_res.res walkerrec.rc
ppcx64 -Twin64 -Px86_64 -MObjFPC -Scghi -O2 -WG -vew @"$CFG" -Fo"$HERE/codecs/win64" -FU"$WORK/units" \
  -o"$OUT/WalkerRec.exe" walkerrec.lpr
ls -la "$OUT/WalkerRec.exe"
