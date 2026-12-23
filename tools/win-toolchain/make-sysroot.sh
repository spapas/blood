#!/bin/bash
# Build the Windows x64 Blood sysroot (import + CRT libs) from mingw-w64 packages.
#
# Usage: make-sysroot.sh <out-lib-dir>
# Needs: x86_64-w64-mingw32-ar, mingw-w64-x86-64-dev, gcc-mingw-w64-x86-64
# (Ubuntu 24.04: apt-get install mingw-w64-x86-64-dev gcc-mingw-w64-x86-64).
#
# The generated .lib files keep MSVC library names so Blood's existing
# WINDOWS_SYSTEM_LIBS link arguments resolve them without Visual Studio Build
# Tools or the Windows SDK. Everything is under permissive MinGW-w64 licenses.
set -euo pipefail

OUT="${1:?usage: make-sysroot.sh <out-lib-dir>}"
TRIPLE_LIB="/usr/x86_64-w64-mingw32/lib"
GCC_DIR="$(dirname "$(find /usr/lib/gcc/x86_64-w64-mingw32 -name crtbegin.o | sort -V | tail -1)")"
GCC_LIB="$GCC_DIR/libgcc.a"
GCC_EH_LIB="$GCC_DIR/libgcc_eh.a"

rm -rf "$OUT"
mkdir -p "$OUT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# msvcrt.lib carries the MinGW CRT startup (crt2.o + crtbegin/crtend) plus the
# runtime archives it pulls: libmingw32, libmingwex, UCRT wrappers, moldname,
# libgcc/libgcc_eh. `__image_base__` and `__chkstk` aliases are supplied by the
# linker recipes in compiler/drive_core/toolchain/win_lld.blood.
cat > "$TMP/msvcrt.mri" <<EOF
CREATE $OUT/msvcrt.lib
ADDMOD $TRIPLE_LIB/crt2.o
ADDMOD $GCC_DIR/crtbegin.o
ADDMOD $GCC_DIR/crtend.o
ADDLIB $TRIPLE_LIB/libmingw32.a
ADDLIB $TRIPLE_LIB/libmingwex.a
ADDLIB $TRIPLE_LIB/libucrt.a
ADDLIB $TRIPLE_LIB/libmoldname.a
ADDLIB $GCC_LIB
ADDLIB $GCC_EH_LIB
SAVE
END
EOF
(cd "$TMP" && x86_64-w64-mingw32-ar -M < msvcrt.mri)
# Drop the GUI wmain alias so lld-link does not warn "found both wmain and main".
x86_64-w64-mingw32-ar d "$OUT/msvcrt.lib" lib64_libmingw32_a-ucrtexewin.o

cp "$TRIPLE_LIB/libucrt.a" "$OUT/ucrt.lib"
cp "$TRIPLE_LIB/libmoldname.a" "$OUT/oldnames.lib"
for lib in kernel32 synchronization bcrypt ws2_32 advapi32 user32 shell32 ole32; do
  cp "$TRIPLE_LIB/lib${lib}.a" "$OUT/${lib}.lib"
done
x86_64-w64-mingw32-ar rcs "$OUT/vcruntime.lib"
x86_64-w64-mingw32-ar rcs "$OUT/legacy_stdio_definitions.lib"
x86_64-w64-mingw32-ar rcs "$OUT/legacy_stdio_wide_specifiers.lib"
rm -f "$OUT"/st??????
ls -l "$OUT"
