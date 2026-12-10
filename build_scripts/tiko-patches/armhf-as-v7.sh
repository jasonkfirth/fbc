#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor package qualification
# ----------------------------------------------------
#
# File: armhf-as-v7.sh
#
# Purpose:
#
#     Assemble host-Clang ARMHF output using Debian and Ubuntu's ARMv7-A ABI
#     baseline instead of the assembler's older default CPU.
#
# Responsibilities:
#
#     * select ARM mode and the VFPv3-D16 hard-float profile
#     * pass all FreeBASIC-supplied assembler arguments through unchanged
#
# This file intentionally does NOT compile or link source code.
#

set -euo pipefail
exec /usr/bin/as -march=armv7-a -mfpu=vfpv3-d16 "$@"

# end of armhf-as-v7.sh
