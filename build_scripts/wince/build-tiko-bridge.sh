#!/usr/bin/env bash
#
# Project: Tiko Windows CE package tools
# --------------------------------------
#
# File: build-tiko-bridge.sh
#
# Purpose:
#
#     Build the Windows CE ARM FBC host-bridge client.
#
# Responsibilities:
#
#     - compile the client with the pinned CeGCC toolchain image
#     - verify that the result is a Windows CE ARM executable
#     - write the binary to the selected package staging path
#
# This file intentionally does NOT contain:
#
#     - Tiko compilation or package assembly
#     - the Linux host compiler service
#     - Windows CE ROM or emulator installation
#

set -euo pipefail
trap 'status=$?; echo "ERROR: build-tiko-bridge.sh failed at line $LINENO (status $status)" >&2' ERR

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUTPUT="${WINCE_TIKO_BRIDGE_OUTPUT:-$ROOT/out/wince/tiko-fbc-bridge.exe}"
TOOLCHAIN_IMAGE="${WINCE_TOOLCHAIN_IMAGE:-freebasic-wince-toolchain:noble}"

die() {
	echo "ERROR: $*" >&2
	exit 1
}

command -v docker >/dev/null 2>&1 || die "docker is required"
case "$OUTPUT" in
	"$ROOT"/*) output_relative="${OUTPUT#"$ROOT"/}" ;;
	*) die "output path must be below the repository root: $OUTPUT" ;;
esac

mkdir -p "$(dirname "$OUTPUT")"
docker run --rm \
	-v "$ROOT:/repo" \
	-w /repo \
	"$TOOLCHAIN_IMAGE" \
	bash -euo pipefail -c '
		output_path="$1"
		source_path="$2"
		arm-mingw32ce-gcc -O2 -o "$output_path" "$source_path"
		arm-mingw32ce-objdump -f "$output_path" |
			grep -Eq "file format pei?-arm-wince-little"
	' _ "/repo/$output_relative" /repo/build_scripts/wince/tiko-fbc-bridge.c

echo "Windows CE bridge client ready: $OUTPUT"

# end of build-tiko-bridge.sh
