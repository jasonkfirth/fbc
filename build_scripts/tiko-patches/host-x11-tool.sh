#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor package qualification
# ----------------------------------------------------
#
# File: host-x11-tool.sh
#
# Purpose:
#
#     Run the host X11 automation tools in target containers that do not
#     provide the required Xvfb or xdotool behavior.
#
# Responsibilities:
#
#     * run the selected x86_64 host utility with the host dynamic loader
#     * point Xvfb at the mounted host fonts and keyboard maps
#
# This file intentionally does NOT run the target application or terminal.
#

set -euo pipefail

host_loader=/host/lib64/ld-linux-x86-64.so.2
host_library_path=/host/usr/lib/x86_64-linux-gnu:/host/lib/x86_64-linux-gnu
tool_name="${0##*/}"
case "$tool_name" in
	Xvfb)
		export XKB_CONFIG_ROOT=/host/usr/share/xkeyboard-config-2
		exec "$host_loader" --library-path "$host_library_path" \
			/host/usr/bin/Xvfb "$@" \
			-fp /host/usr/share/fonts/X11/misc \
			-xkbdir /host/usr/share/xkeyboard-config-2
		;;
		xdotool)
		exec "$host_loader" --library-path "$host_library_path" \
			"/host/usr/bin/$tool_name" "$@"
		;;
		xkbcomp)
		exec "$host_loader" --library-path "$host_library_path" \
			/host/usr/bin/xkbcomp "$@"
		;;
	*)
		echo "unsupported host X11 tool: $tool_name" >&2
		exit 2
		;;
esac

# end of host-x11-tool.sh
