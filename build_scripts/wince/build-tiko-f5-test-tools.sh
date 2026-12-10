#!/usr/bin/env bash
#
# Project: Tiko Windows CE qualification
# --------------------------------------
#
# File: build-tiko-f5-test-tools.sh
#
# Purpose:
#
#     Build the small CE-side launchers used by the blank-image F5 test.
#
# Responsibilities:
#
#     - compile the console installer and F5 UI driver for ARM CE
#     - compile the direct ShellExecuteEx bridge probe
#     - link Toolhelp process inspection into the F5 driver
#     - verify both outputs are Windows CE ARM executables
#
# This file intentionally does NOT contain:
#
#     - Tiko or FreeBASIC compilation
#     - emulator startup or ROM setup
#     - test source staging or result interpretation
#

set -euo pipefail
trap 'status=$?; echo "ERROR: build-tiko-f5-test-tools.sh failed at line $LINENO (status $status)" >&2' ERR

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUTPUT_DIR="${WINCE_TIKO_F5_TOOLS_OUTDIR:-$ROOT/out/wince/tiko-f5-test-tools}"
TOOLCHAIN_IMAGE="${WINCE_TOOLCHAIN_IMAGE:-freebasic-wince-toolchain:noble}"

command -v docker >/dev/null 2>&1 || {
	echo "ERROR: docker is required" >&2
	exit 1
}
case "$OUTPUT_DIR" in
	"$ROOT"/*) output_relative="${OUTPUT_DIR#"$ROOT"/}" ;;
	*) echo "ERROR: output directory must be below the repository root" >&2; exit 1 ;;
esac
mkdir -p "$OUTPUT_DIR"

docker run --rm \
	-v "$ROOT:/repo" \
	-w /repo \
	"$TOOLCHAIN_IMAGE" \
	bash -euo pipefail -c '
		output_directory="/repo/$1"
		arm-mingw32ce-gcc -O2 \
			-o "$output_directory/tiko-f5-launcher.exe" \
			/repo/build_scripts/wince/tiko-f5-launcher.c -ltoolhelp
		arm-mingw32ce-gcc -O2 \
			-o "$output_directory/tiko-ce-console-install.exe" \
			/repo/build_scripts/wince/tiko-ce-console-install.c
		arm-mingw32ce-gcc -O2 \
			-o "$output_directory/tiko-shellapi-probe.exe" \
			/repo/build_scripts/wince/tiko-shellapi-probe.c
		for executable in \
			"$output_directory/tiko-f5-launcher.exe" \
			"$output_directory/tiko-ce-console-install.exe" \
			"$output_directory/tiko-shellapi-probe.exe"; do
			arm-mingw32ce-objdump -f "$executable" |
				grep -Eq "file format pei?-arm-wince-little"
		done
	' _ "$output_relative"

echo "Windows CE Tiko F5 test tools ready: $OUTPUT_DIR"

# end of build-tiko-f5-test-tools.sh
