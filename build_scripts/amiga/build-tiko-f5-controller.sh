#!/usr/bin/env bash
#
# Project: FreeBASIC AmigaOS qualification tools
# ----------------------------------------------
#
# File: build_scripts/amiga/build-tiko-f5-controller.sh
#
# Purpose:
#
#     Build the native controller that opens Tiko in FS-UAE and sends F5.
#
# Responsibilities:
#
#     - compile amiga-send-f5.c with the local m68k-amigaos toolchain
#     - prefer the NDK 3.2R4 headers over the older default NDK headers
#     - keep the Amiga-specific linker and header setup in one repeatable command
#
# This file intentionally does NOT contain:
#
#     - Amiga Kickstart or Workbench installation
#     - FS-UAE session startup or screenshot handling
#     - FreeBASIC compilation or Tiko package assembly
#

set -euo pipefail
trap 'echo "ERROR: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

TOOLCHAIN_ROOT="${AMIGA_TOOLCHAIN_ROOT:-$ROOT/out/amiga/toolchain}"
OUTPUT="${AMIGA_TIKO_F5_CONTROLLER_OUTPUT:-$ROOT/out/tiko-odd-platform-final/amiga-f5-controller/amiga-send-f5}"
SOURCE="$SCRIPT_DIR/amiga-send-f5.c"
LIBNIX_INCLUDE="$TOOLCHAIN_ROOT/m68k-amigaos/libnix/include"
TEMP_INCLUDE=""

die() {
	echo "ERROR: $*" >&2
	exit 1
}

cleanup() {
	if [ -n "$TEMP_INCLUDE" ] && [ -d "$TEMP_INCLUDE" ]; then
		rm -rf -- "$TEMP_INCLUDE"
	fi
}

trap cleanup EXIT

[ -f "$SOURCE" ] || die "controller source not found: $SOURCE"
[ -x "$TOOLCHAIN_ROOT/bin/m68k-amigaos-gcc" ] || \
	die "m68k-amigaos-gcc not found below $TOOLCHAIN_ROOT"
[ -d "$TOOLCHAIN_ROOT/m68k-amigaos/ndk-include" ] || \
	die "NDK 3.2R4 headers not found below $TOOLCHAIN_ROOT"
[ -d "$LIBNIX_INCLUDE" ] || die "Libnix headers not found: $LIBNIX_INCLUDE"

TEMP_INCLUDE="$(mktemp -d "${TMPDIR:-/tmp}/amiga-libnix-include.XXXXXX")"
for header in "$LIBNIX_INCLUDE"/*; do
	[ -e "$header" ] || continue
	ln -s "$header" "$TEMP_INCLUDE/$(basename "$header")"
done

mkdir -p "$(dirname "$OUTPUT")"
"$TOOLCHAIN_ROOT/bin/m68k-amigaos-gcc" \
	-m68020 -O2 -fno-common -D_WCHAR_T_=int -Wall -Wextra -Werror \
	-noixemul -nostdinc \
	-I"$TOOLCHAIN_ROOT/m68k-amigaos/ndk-include" \
	-I"$TEMP_INCLUDE" \
	-I"$TOOLCHAIN_ROOT/lib/gcc/m68k-amigaos/6.5.0b/include" \
	-I"$TOOLCHAIN_ROOT/m68k-amigaos/sys-include" \
	-I"$TOOLCHAIN_ROOT/m68k-amigaos/include" \
	"$SOURCE" -o "$OUTPUT"

echo "Built AmigaOS Tiko F5 controller: $OUTPUT"

# end of build_scripts/amiga/build-tiko-f5-controller.sh
