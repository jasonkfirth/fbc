#!/usr/bin/env bash
#
# Project: FreeBASIC Windows CE ARM toolchain packages
# ---------------------------------------------------
#
# File: export-cegcc-arm-toolchain.sh
#
# Purpose:
#
#     Export the pinned CeGCC tools used by the FreeBASIC CE cross-SDK.
#
# Responsibilities:
#
#     - archive the toolchain image's /opt/cegcc-arm tree
#     - verify the ARM compiler, assembler, linker, and archiver are present
#     - save a host-side tar.xz package for the Tiko CE bundle
#
# This file intentionally does NOT contain:
#
#     - FreeBASIC, gfxlib2, or sfxlib construction
#     - Windows CE ROM acquisition or emulator setup
#     - Tiko package assembly
#

set -euo pipefail
trap 'status=$?; echo "ERROR: export-cegcc-arm-toolchain.sh failed at line $LINENO (status $status)" >&2' ERR

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUTPUT_DIR="${WINCE_PACKAGE_OUTDIR:-$ROOT/out/wince/packages/compiler}"
OUTPUT_NAME="CeGCC-9.3.0-host-linux-x86_64.tar.xz"
TOOLCHAIN_IMAGE="${WINCE_TOOLCHAIN_IMAGE:-freebasic-wince-toolchain:noble}"

command -v docker >/dev/null 2>&1 || {
	echo "ERROR: docker is required" >&2
	exit 1
}
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

docker run --rm \
	-v "$OUTPUT_DIR:/out" \
	"$TOOLCHAIN_IMAGE" \
	bash -euo pipefail -c '
		temporary_archive="/out/.CeGCC-9.3.0-host-linux-x86_64.tar.xz.tmp"
		output_archive="/out/CeGCC-9.3.0-host-linux-x86_64.tar.xz"
		tar -C /opt -cJf "$temporary_archive" cegcc-arm
		tar -tJf "$temporary_archive" | grep -Fx "cegcc-arm/bin/arm-mingw32ce-gcc"
		tar -tJf "$temporary_archive" | grep -Fx "cegcc-arm/bin/arm-mingw32ce-as"
		tar -tJf "$temporary_archive" | grep -Fx "cegcc-arm/bin/arm-mingw32ce-ld"
		tar -tJf "$temporary_archive" | grep -Fx "cegcc-arm/bin/arm-mingw32ce-ar"
	mv "$temporary_archive" "$output_archive"
	'

echo "CeGCC host toolchain package ready: $OUTPUT_DIR/$OUTPUT_NAME"

# end of export-cegcc-arm-toolchain.sh
