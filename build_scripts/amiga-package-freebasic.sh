#!/usr/bin/env bash
#
# Project: FreeBASIC AmigaOS package
# ----------------------------------
#
# File: amiga-package-freebasic.sh
#
# Purpose:
#
#     Assemble a relocatable AmigaOS m68k compiler distribution from a
#     native FreeBASIC compiler and the matching target headers and libraries.
#
# Responsibilities:
#
#     - stage the compiler, include files, runtime libraries, and license
#     - create LHA and ZIP archives for AmigaOS and host-side transfer
#     - verify both archives and record their checksums
#
# This file intentionally does NOT contain:
#
#     - compiler or target-library builds
#     - AmigaOS emulator startup or test selection
#     - AmigaOS SDK provisioning
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
AMIGA_ROOT="${AMIGA_ROOT:-$ROOT/out/amiga}"
FBC_PREFIX="${AMIGA_FBC_PREFIX:-$ROOT}"
OUTPUT_DIR="${AMIGA_PACKAGE_DIR:-$AMIGA_ROOT/packages}"
NATIVE_FBC="${AMIGA_NATIVE_FBC:-$AMIGA_ROOT/native-fbc}"
GCC_PACK_ARCHIVE="${AMIGA_GCC_PACK_ARCHIVE:-$AMIGA_ROOT/toolchains/GCC-Pack-1.0.lha}"
GCC_PACK_URL="https://rastport.com/techblog/gcc-pack/gcc-pack-1.0.lha"
GCC_PACK_SHA256="1eed7da4f641456c87a0472634a6a7d98081759268464c962c5034bc67992683"
PACKAGE_NAME="FreeBASIC-1.20.6-1-AmigaOS-m68k"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v lha >/dev/null 2>&1 || die "lha is required to create the AmigaOS archive"
command -v zip >/dev/null 2>&1 || die "zip is required to create the transfer archive"
command -v unzip >/dev/null 2>&1 || die "unzip is required to verify the transfer archive"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required to verify the toolchain archive"

[ -f "$NATIVE_FBC" ] || die "native AmigaOS compiler not found: $NATIVE_FBC"
[ -d "$FBC_PREFIX/inc" ] || die "FreeBASIC include tree not found below: $FBC_PREFIX"
[ -d "$FBC_PREFIX/lib/freebasic/amiga-m68k" ] || \
    die "AmigaOS runtime libraries not found below: $FBC_PREFIX"

# The native compiler invokes GCC-Pack's a.out linker and ixemul startup.
# The cross SDK's Hunk startup and newlib archive are not interchangeable
# with this pair, even though both builds target the same m68k CPU.
TARGET_LIB="$FBC_PREFIX/lib/freebasic/amiga-m68k"
startup_magic="$(od -An -tx1 -N4 "$TARGET_LIB/fbrt0.o" | tr -d '[:space:]')"
runtime_magic="$(od -An -tx1 -N8 "$TARGET_LIB/libfb.a" | tr -d '[:space:]')"
[ "$startup_magic" = 00020107 ] && [ "$runtime_magic" = 213c617263683e0a ] || \
    die "Set AMIGA_FBC_PREFIX to the staged GCC-Pack a.out runtime and headers"

if [ ! -f "$GCC_PACK_ARCHIVE" ]; then
    mkdir -p "$(dirname "$GCC_PACK_ARCHIVE")"
    command -v curl >/dev/null 2>&1 || die "curl is required to fetch GCC-Pack 1.0"
    GCC_PACK_DOWNLOAD="$GCC_PACK_ARCHIVE.download"
    curl -fL --retry 2 --connect-timeout 20 --max-time 180 \
        "$GCC_PACK_URL" -o "$GCC_PACK_DOWNLOAD"
    printf '%s  %s\n' "$GCC_PACK_SHA256" "$GCC_PACK_DOWNLOAD" | \
        sha256sum -c - >/dev/null || die "downloaded GCC-Pack 1.0 checksum does not match"
    mv -f "$GCC_PACK_DOWNLOAD" "$GCC_PACK_ARCHIVE"
fi
printf '%s  %s\n' "$GCC_PACK_SHA256" "$GCC_PACK_ARCHIVE" | sha256sum -c - >/dev/null || \
    die "GCC-Pack 1.0 checksum does not match"
lha t "$GCC_PACK_ARCHIVE" >/dev/null || die "GCC-Pack 1.0 LHA archive is invalid"

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
STAGE_ROOT="$(mktemp -d "$OUTPUT_DIR/.amiga-package-stage.XXXXXX")"
VERIFY_ROOT="$(mktemp -d "$OUTPUT_DIR/.amiga-package-verify.XXXXXX")"
PACKAGE_ROOT="$STAGE_ROOT/$PACKAGE_NAME"
ARCHIVE_LHA="$OUTPUT_DIR/$PACKAGE_NAME.lha"
ARCHIVE_ZIP="$OUTPUT_DIR/$PACKAGE_NAME.zip"
TMP_LHA="$OUTPUT_DIR/.$PACKAGE_NAME.lha.tmp"
TMP_ZIP="$OUTPUT_DIR/.$PACKAGE_NAME.zip.tmp"

cleanup() {
    rm -rf "$STAGE_ROOT" "$VERIFY_ROOT"
    rm -f "$TMP_LHA" "$TMP_ZIP"
}
trap cleanup EXIT

mkdir -p "$PACKAGE_ROOT/C" "$PACKAGE_ROOT/inc" \
    "$PACKAGE_ROOT/lib/freebasic" "$PACKAGE_ROOT/doc" \
    "$PACKAGE_ROOT/toolchains"
install -m 755 "$NATIVE_FBC" "$PACKAGE_ROOT/C/fbc"
cp -a "$FBC_PREFIX/inc/." "$PACKAGE_ROOT/inc/"
cp -a "$FBC_PREFIX/lib/freebasic/amiga-m68k" "$PACKAGE_ROOT/lib/freebasic/"
install -m 644 "$ROOT/doc/gpl.txt" "$PACKAGE_ROOT/LICENSE.txt"
install -m 644 "$ROOT/doc/fbc.1" "$PACKAGE_ROOT/doc/fbc.1"
install -m 644 "$ROOT/changelog.txt" "$PACKAGE_ROOT/doc/changelog.txt"
install -m 644 "$GCC_PACK_ARCHIVE" \
    "$PACKAGE_ROOT/toolchains/GCC-Pack-1.0.lha"

cat > "$PACKAGE_ROOT/README-AmigaOS.txt" <<'EOF'
FreeBASIC 1.20.6-1 for AmigaOS m68k
==================================

This distribution contains the native AmigaOS compiler, FreeBASIC include
files, the matching amiga-m68k runtime libraries, and the native GCC-Pack 1.0
installer archive under toolchains/.

Install GCC-Pack 1.0 first and select its C standard library includes.
GCC-Pack requires the separately supplied Amiga NDK
3.2R4 archive. Its installer creates the GG: assign used by this FreeBASIC
compiler. Reboot after installation, or run the GCC-Pack startup commands
before launching Tiko. Select the 68020 soft-float ixemul.library when asked;
Both GCC-Pack's native gcc process and the programs built with this package
use ixemul. The AmigaOS LIBS: directory must also contain
the Workbench mathieeedoubbas.library used by ixemul.

Install the FreeBASIC archive under SYS:FreeBASIC and copy C/fbc to C:fbc.
Keep the include and lib directories together. From an AmigaDOS shell,
compile with:

    fbc -prefix SYS:FreeBASIC -target amiga-m68k hello.bas

The native compiler uses GCC-Pack's GG:bin/gcc and ixemul. The bundled
runtime is built for the AmigaOS m68k target with the 68020 instruction set
and software floating point.
EOF

(
    cd "$STAGE_ROOT"
    lha a "$TMP_LHA" "$PACKAGE_NAME"
    zip -q -r -9 "$TMP_ZIP" "$PACKAGE_NAME"
)

lha t "$TMP_LHA" >/dev/null
grep -q "$PACKAGE_NAME/C/fbc" < <(lha l "$TMP_LHA") || \
    die "LHA archive is missing the native compiler"
grep -q "$PACKAGE_NAME/toolchains/GCC-Pack-1.0.lha" < <(lha l "$TMP_LHA") || \
    die "LHA archive is missing the native GCC toolchain"
unzip -tq "$TMP_ZIP"

(
    cd "$VERIFY_ROOT"
    lha xq "$TMP_LHA"
)
diff -qr "$PACKAGE_ROOT" "$VERIFY_ROOT/$PACKAGE_NAME" >/dev/null || \
    die "LHA archive contents differ from the staged package"

mv -f "$TMP_LHA" "$ARCHIVE_LHA"
mv -f "$TMP_ZIP" "$ARCHIVE_ZIP"
(cd "$OUTPUT_DIR" && sha256sum "$PACKAGE_NAME.lha" "$PACKAGE_NAME.zip" \
    > "$PACKAGE_NAME.SHA256SUMS")

echo "AmigaOS package ready:"
ls -lh "$ARCHIVE_LHA" "$ARCHIVE_ZIP" "$OUTPUT_DIR/$PACKAGE_NAME.SHA256SUMS"

# end of amiga-package-freebasic.sh
