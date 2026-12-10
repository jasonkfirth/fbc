#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor qualification
# ---------------------------------------------
#
# File: riscv64-as-rv64gc.sh
#
# Purpose:
#
#     Let Rocky Linux 10 binutils assemble FreeBASIC's RISC-V 64-bit output,
#     whose architecture attribute uses extension names newer than that GAS.
#
# Responsibilities:
#
#     * replace the source architecture attribute with the supported rv64gc
#       baseline before invoking the target assembler
#     * pass all other assembler arguments through unchanged
#
# This file intentionally does NOT contain:
#
#     * FreeBASIC code generation
#     * target linking or package setup
#

set -euo pipefail

assembly_source=""
for argument in "$@"; do
	if [[ "$argument" == *.asm && -f "$argument" ]]; then
		assembly_source="$argument"
	fi
done

if [[ -z "$assembly_source" ]]; then
	exec /usr/bin/as "$@"
fi

temporary_source="$(mktemp "${TMPDIR:-/tmp}/fbc-riscv-as.XXXXXX")"
trap 'rm -f "$temporary_source"' EXIT
awk '
	index($0, ".attribute arch,") != 0 {
		print ".attribute arch, \"rv64gc\""
		next
	}
	{ print }
' "$assembly_source" > "$temporary_source"
if grep -q 'zaamo' "$temporary_source"; then
	filtered_source="${temporary_source}.filtered"
	awk 'index($0, "zaamo") == 0 { print }' "$temporary_source" > "$filtered_source"
	mv "$filtered_source" "$temporary_source"
	echo "Replaced unsupported RISC-V assembler ISA metadata with the target baseline." >&2
fi

assembler_arguments=()
for argument in "$@"; do
	if [[ "$argument" == "$assembly_source" ]]; then
		assembler_arguments+=("$temporary_source")
	else
		assembler_arguments+=("$argument")
	fi
done

/usr/bin/as "${assembler_arguments[@]}"

# end of riscv64-as-rv64gc.sh
