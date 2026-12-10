#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor package qualification
# ----------------------------------------------------
#
# File: host-clang-cross-gcc.sh
#
# Purpose:
#
#     Compile FreeBASIC-generated C to target assembly with the native Clang
#     mounted by the Linux package matrix runner.
#
# Responsibilities:
#
#     * select a Clang target triple for the current package architecture
#     * preserve FreeBASIC's compiler flags for C-to-assembly compilation
#     * leave target linking to the GCC installed in the target container
#
# This file intentionally does NOT contain package or runtime test logic.
#

set -euo pipefail

target=""
case "${FBC_ARCH:-}" in
	arm64|aarch64) target="aarch64-linux-gnu" ;;
	armhf|armv7|armv7h|armv7l) target="armv7-linux-gnueabihf" ;;
	armel) target="armv5te-linux-gnueabi" ;;
	ppc64el|ppc64le) target="powerpc64le-linux-gnu" ;;
	s390x) target="s390x-linux-gnu" ;;
	riscv64) target="riscv64-linux-gnu" ;;
	loong64) target="loongarch64-linux-gnu" ;;
	i386|i586) target="i386-linux-gnu" ;;
	*)
		exec /usr/bin/gcc "$@"
		;;
esac

for argument in "$@"; do
	if [[ "$argument" == "-S" ]]; then
		loader=/host/lib64/ld-linux-x86-64.so.2
		library_path=/host/usr/lib/x86_64-linux-gnu:/host/lib/x86_64-linux-gnu:/host/usr/lib/llvm-21/lib
		clang_arguments=()
		for clang_argument in "$@"; do
			if [[ "$target" == s390x-linux-gnu && "$clang_argument" == "-march=z900" ]]; then
				clang_argument=-march=arch8
			fi
			if [[ ( "$target" == armv7-linux-gnueabihf || \
			       "$target" == armv5te-linux-gnueabi || \
			       "$target" == loongarch64-linux-gnu ) && \
			      "$clang_argument" == "-frounding-math" ]]; then
				continue
			fi
			clang_arguments+=("$clang_argument")
		done
		if [[ "$target" == armv7-linux-gnueabihf ]]; then
			# Debian/Ubuntu armhf uses the ARMv7-A hard-float baseline.
			# Set it last because GCC may report an older default CPU.
			clang_arguments+=(-march=armv7-a -marm -mfloat-abi=hard -mfpu=vfpv3-d16)
		fi
		if [[ "$target" == riscv64-linux-gnu ]]; then
			# Use the baseline RISC-V 64-bit Linux ISA supported by Rocky 10 binutils.
			clang_arguments+=(-march=rv64gc)
		fi
		exec "$loader" --library-path "$library_path" \
			/host/usr/lib/llvm-21/bin/clang --target="$target" -fno-addrsig "${clang_arguments[@]}"
	fi
done

exec /usr/bin/gcc "$@"

# end of host-clang-cross-gcc.sh
