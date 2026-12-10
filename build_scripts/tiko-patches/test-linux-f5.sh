#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor qualification
# ---------------------------------------------
#
# File: test-linux-f5.sh
#
# Purpose:
#
#     Verify a Unix Tiko package by building and running a small console
#     program and a small graphical program with the editor's F5 command.
#
# Responsibilities:
#
#     * start an isolated Xvfb display
#     * install a private Tiko settings profile for each F5 mode
#     * send F5 through xdotool and verify the compiled program's result
#     * verify console and GUI profiles create the expected terminal window
#
# This file intentionally does NOT contain:
#
#     * package installation or FreeBASIC build steps
#     * target-specific package manager setup
#

set -eEuo pipefail
trap 'status=$?; echo "ERROR at test-linux-f5.sh:$LINENO: $BASH_COMMAND (status $status)" >&2' ERR
set -x

APP="${TIKO_APP:-/usr/local/bin/tiko-editor}"
OUTPUT_DIR="${TIKO_TEST_OUTPUT:-/tmp/tiko-f5-results}"
CONFIG_HOME="${TIKO_TEST_CONFIG_HOME:-/tmp/tiko-f5-config}"
DISPLAY_NUMBER="${TIKO_TEST_DISPLAY:-:99}"
DISPLAY_RESOLUTION="${TIKO_TEST_RESOLUTION:-1280x800x24}"
WAIT_SECONDS="${TIKO_TEST_WAIT_SECONDS:-300}"
PYTHON_BIN="${TIKO_PYTHON_BIN:-python3}"
XDOTOOL_BIN="${TIKO_XDOTOOL_BIN:-xdotool}"
EDITOR_WINDOW_PATTERN="${TIKO_EDITOR_WINDOW_PATTERN:-^Tiko - }"
FBC_BIN="${TIKO_FBC_BIN:-fbc}"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

require_tool() {
	command -v "$1" >/dev/null 2>&1 || fail "required tool not found: $1"
}

wait_for_window() {
	local title="$1"
	local attempt
	for ((attempt = 0; attempt < WAIT_SECONDS; attempt++)); do
		window_id="$("$XDOTOOL_BIN" search --name "$title" 2>/dev/null | tail -n 1 || true)"
		if [[ -n "$window_id" ]]; then
			return 0
		fi
		if [[ -n "${editor_pid:-}" ]]; then
			if ! ps -p "$editor_pid" >/dev/null 2>&1; then
				return 2
			fi
		fi
		sleep 1
	done
	return 1
}

open_editor_window() {
	local title="$1"
	local description="$2"
	local wait_status
	if wait_for_window "$title"; then
		# X11 can report the window before Tiko is ready to handle its first key.
		sleep 5
		return 0
	else
		wait_status=$?
	fi
	if [[ "$wait_status" -eq 2 ]]; then
		if wait "$editor_pid"; then editor_status=0; else editor_status=$?; fi
		fail "$description editor exited with status $editor_status before opening its window"
	fi
	fail "$description test source did not open in Tiko before timeout"
}

wait_for_result() {
	local result_file="$1"
	local expected_text="$2"
	local attempt
	for ((attempt = 0; attempt < WAIT_SECONDS; attempt++)); do
		if [[ -f "$result_file" ]] && grep -Fxq "$expected_text" "$result_file"; then
			return 0
		fi
		if [[ -n "${editor_pid:-}" ]]; then
			if ! ps -p "$editor_pid" >/dev/null 2>&1; then
				return 2
			fi
		fi
		sleep 1
	done
	return 1
}

terminal_window_ids() {
	{
		"$XDOTOOL_BIN" search --onlyvisible --name 'Tiko F5 Console' 2>/dev/null || true
		"$XDOTOOL_BIN" search --onlyvisible --class XTerm 2>/dev/null || true
	} | sort -u
}

close_windows() {
	local window_id
	local attempt
	local terminal_pid
	for window_id in $(terminal_window_ids); do
		"$XDOTOOL_BIN" windowclose "$window_id" >/dev/null 2>&1 || true
	done
	# WM_DELETE is asynchronous; clear the old terminal before searching for Tiko.
	for ((attempt = 0; attempt < 20; attempt++)); do
		[[ -z "$(terminal_window_ids)" ]] && break
		sleep 0.25
	done
	if [[ -f "$OUTPUT_DIR/xterm.pid" ]]; then
		terminal_pid="$(cat "$OUTPUT_DIR/xterm.pid")"
		if [[ "$terminal_pid" =~ ^[0-9]+$ ]] && ps -p "$terminal_pid" >/dev/null 2>&1; then
			kill "$terminal_pid" >/dev/null 2>&1 || true
		fi
	fi
}

count_terminal_windows() {
	local window_ids
	window_ids="$(terminal_window_ids)"
	if [[ -z "$window_ids" ]]; then
		echo 0
	else
		printf '%s\n' "$window_ids" | wc -l
	fi
}

wait_for_terminal_window() {
	local attempt
	for ((attempt = 0; attempt < 40; attempt++)); do
		if [[ -n "$(terminal_window_ids)" ]]; then return 0; fi
		sleep 0.25
	done
	return 1
}

check_no_terminal_window() {
	local attempt
	local window_ids
	for ((attempt = 0; attempt < 12; attempt++)); do
		window_ids="$(terminal_window_ids)"
		[[ -z "$window_ids" ]] || return 1
		sleep 0.25
	done
	return 0
}

stop_editor() {
	if [[ -n "${editor_pid:-}" ]]; then
		kill "$editor_pid" >/dev/null 2>&1 || true
		wait "$editor_pid" >/dev/null 2>&1 || true
		editor_pid=""
	fi
}

cleanup() {
	local status=$?
	stop_editor
	close_windows
	if [[ -n "${xvfb_pid:-}" ]]; then
		kill "$xvfb_pid" >/dev/null 2>&1 || true
		wait "$xvfb_pid" >/dev/null 2>&1 || true
	fi
	if [[ "$status" -ne 0 ]]; then
		echo "Tiko F5 qualification failed; logs are in $OUTPUT_DIR" >&2
	fi
}

if [[ "${TIKO_USE_EXTERNAL_X11_SERVER:-0}" != "1" ]]; then
	require_tool Xvfb
fi
	require_tool "$XDOTOOL_BIN"
require_tool xterm
require_tool "$FBC_BIN"
require_tool grep
require_tool "$PYTHON_BIN"
require_tool ps
if [[ ! -x "$APP" ]]; then
	echo "Installed Tiko launcher details:" >&2
	ls -ld "$APP" "$(dirname "$APP")" 2>&1 || true
	readlink "$APP" 2>/dev/null || true
	if command -v pacman >/dev/null 2>&1; then
		echo "Pacman file list for tiko-editor:" >&2
		pacman -Ql tiko-editor 2>&1 || true
		echo "Pacman file verification for tiko-editor:" >&2
		pacman -Qkk tiko-editor 2>&1 || true
	fi
	find /opt/tiko-editor -maxdepth 3 -type f -print 2>&1 | head -40 || true
	fail "installed Tiko executable not found: $APP"
fi
mkdir -p "$OUTPUT_DIR" "$CONFIG_HOME/tiko-editor"
trap cleanup EXIT

# Use the installed X terminal consistently in the disposable test session.
# Some distributions ship a desktop terminal launcher that requires a user
# session bus which is not available inside these package test containers.
mkdir -p "$CONFIG_HOME/bin"
cat > "$CONFIG_HOME/bin/x-terminal-emulator" <<'TERMINAL'
#!/bin/sh
printf 'x-terminal-emulator called:' >> "$TIKO_TEST_OUTPUT/terminal-launch.log"
printf ' <%s>' "$@" >> "$TIKO_TEST_OUTPUT/terminal-launch.log"
printf '\n' >> "$TIKO_TEST_OUTPUT/terminal-launch.log"
if [ "${TIKO_HOST_X11_TOOLS:-0}" = "1" ]; then
	/host/lib64/ld-linux-x86-64.so.2 \
		--library-path /host/usr/lib/x86_64-linux-gnu \
		/host/usr/bin/xterm -title 'Tiko F5 Console' "$@" \
		>> "$TIKO_TEST_OUTPUT/xterm.log" 2>&1
	status=$?
else
	xterm -title 'Tiko F5 Console' "$@" >> "$TIKO_TEST_OUTPUT/xterm.log" 2>&1 &
	terminal_pid=$!
	printf '%s\n' "$terminal_pid" > "$TIKO_TEST_OUTPUT/xterm.pid"
	if wait "$terminal_pid"; then
		status=0
	else
		status=$?
	fi
	rm -f "$TIKO_TEST_OUTPUT/xterm.pid"
fi
printf 'xterm exit status: %s\n' "$status" >> "$TIKO_TEST_OUTPUT/terminal-launch.log"
exit "$status"
TERMINAL
chmod 755 "$CONFIG_HOME/bin/x-terminal-emulator"
PATH="$CONFIG_HOME/bin:$PATH"
export PATH

export DISPLAY="$DISPLAY_NUMBER"
export LIBGL_ALWAYS_SOFTWARE=1
export XDG_CONFIG_HOME="$CONFIG_HOME"
export XDG_RUNTIME_DIR="$CONFIG_HOME/runtime"
export HOME="${TIKO_TEST_HOME:-/tmp/tiko-f5-home}"
mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

if [[ "${TIKO_USE_EXTERNAL_X11_SERVER:-0}" == "1" ]]; then
	case "$DISPLAY" in
		:*)
			display_number="${DISPLAY#:}"
			display_number="${display_number%%.*}"
			display_socket="/tmp/.X11-unix/X${display_number}"
			for ((attempt = 0; attempt < 30; attempt++)); do
				[[ -S "$display_socket" ]] && break
				sleep 1
			done
			[[ -S "$display_socket" ]] || fail "external X11 display socket is unavailable"
			;;
		127.0.0.1:*|localhost:*)
			# SSH reverse forwarding exposes the host X server over TCP inside
			# the guest, so there is no X11 Unix socket to inspect here.
			;;
		*) fail "unsupported external X11 display address: $DISPLAY" ;;
	esac
else
	Xvfb "$DISPLAY" -screen 0 "$DISPLAY_RESOLUTION" -nolisten tcp -ac \
		>"$OUTPUT_DIR/xvfb.log" 2>&1 &
	xvfb_pid=$!
	sleep 2
	kill -0 "$xvfb_pid" 2>/dev/null || fail "Xvfb did not start"
fi

cat > "$OUTPUT_DIR/console.bas" <<'BASIC'
Print "TIKO_CONSOLE_F5_OK"
Open "/tmp/tiko-f5-console-result.txt" For Output As #1
Print #1, "TIKO_CONSOLE_F5_OK"
Close #1
Sleep 10000, 1
BASIC

cat > "$OUTPUT_DIR/gui.bas" <<'BASIC'
ScreenRes 640, 480, 32
If ScreenPtr = 0 Then End 3
Open "/tmp/tiko-f5-gui-result.txt" For Output As #1
Print #1, "TIKO_GUI_F5_OK"
Close #1
Sleep 3000, 1
BASIC

settings_file="$CONFIG_HOME/tiko-editor/tiko_native.ini"
cp "${TIKO_DEFAULT_SETTINGS:-/opt/tiko-editor/tiko_native.ini}" "$settings_file" \
	|| fail "could not seed Tiko's private settings"
set_setting() {
	"$PYTHON_BIN" - "$settings_file" "$1" "$2" <<'PYTHON'
from pathlib import Path
import sys

settings_path = Path(sys.argv[1])
key = sys.argv[2]
value = sys.argv[3]
prefix = key + "="
lines = settings_path.read_text(encoding="utf-8").splitlines()
for index, line in enumerate(lines):
	if line.startswith(prefix):
		lines[index] = prefix + value
		break
else:
	lines.append(prefix + value)
settings_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PYTHON
}

set_setting RestoreSession 0
set_setting RunViaTerminal 0

"$PYTHON_BIN" -c 'from pathlib import Path; Path("/tmp/tiko-f5-console-result.txt").unlink(missing_ok=True); Path("/tmp/tiko-f5-gui-result.txt").unlink(missing_ok=True)'

set_setting ActiveBuildProfile native-console-release
"$APP" "$OUTPUT_DIR/console.bas" >"$OUTPUT_DIR/console-editor.log" 2>&1 &
editor_pid=$!
open_editor_window "$EDITOR_WINDOW_PATTERN" console
"$XDOTOOL_BIN" key --window "$window_id" --clearmodifiers F5 \
	>>"$OUTPUT_DIR/console-editor.log" 2>&1 || fail "could not send F5 to Tiko console profile"
if wait_for_result /tmp/tiko-f5-console-result.txt TIKO_CONSOLE_F5_OK; then
	:
else
	wait_status=$?
	if [[ "$wait_status" -eq 2 ]]; then
		if wait "$editor_pid"; then editor_status=0; else editor_status=$?; fi
		fail "console editor exited with status $editor_status before the program wrote its result"
	fi
	fail "console program did not write its result before timeout"
fi
if ! wait_for_terminal_window; then
	window_ids="$("$XDOTOOL_BIN" search --onlyvisible --name '.*' 2>/dev/null || true)"
	printf '%s\n' "$window_ids" > "$OUTPUT_DIR/visible-window-ids.txt"
	all_window_ids="$("$XDOTOOL_BIN" search --name '.*' 2>/dev/null || true)"
	printf 'DISPLAY=%s\n' "$DISPLAY" > "$OUTPUT_DIR/x-window-diagnostics.txt"
	printf '%s\n' "$all_window_ids" > "$OUTPUT_DIR/all-window-ids.txt"
	for all_window_id in $all_window_ids; do
		printf '%s ' "$all_window_id" >> "$OUTPUT_DIR/x-window-diagnostics.txt"
		"$XDOTOOL_BIN" getwindowname "$all_window_id" 2>/dev/null \
			>> "$OUTPUT_DIR/x-window-diagnostics.txt" || true
		"$XDOTOOL_BIN" getwindowmap "$all_window_id" 2>/dev/null \
			>> "$OUTPUT_DIR/x-window-diagnostics.txt" || true
	done
	for visible_window_id in $window_ids; do
		printf '%s ' "$visible_window_id" >> "$OUTPUT_DIR/visible-windows.txt"
		"$XDOTOOL_BIN" getwindowname "$visible_window_id" 2>/dev/null \
			>> "$OUTPUT_DIR/visible-windows.txt" || true
		"$XDOTOOL_BIN" getwindowclassname "$visible_window_id" 2>/dev/null \
			>> "$OUTPUT_DIR/visible-windows.txt" || true
	done
	ps -ef > "$OUTPUT_DIR/processes-at-console-check.txt"
	fail "console F5 did not open a terminal window"
fi
console_windows="$(count_terminal_windows)"
[[ "$console_windows" -gt 0 ]] || fail "console F5 did not open a terminal window"
printf 'visible_terminal_windows=%s\n' "$console_windows" > "$OUTPUT_DIR/console-window-check.txt"
echo "PASS console program marker; terminal windows=$console_windows"
cp /tmp/tiko-f5-console-result.txt "$OUTPUT_DIR/console-result.txt"
stop_editor
close_windows

set_setting ActiveBuildProfile native-gui-release
"$APP" "$OUTPUT_DIR/gui.bas" >"$OUTPUT_DIR/gui-editor.log" 2>&1 &
editor_pid=$!
open_editor_window "$EDITOR_WINDOW_PATTERN" GUI
"$XDOTOOL_BIN" key --window "$window_id" --clearmodifiers F5 \
	>>"$OUTPUT_DIR/gui-editor.log" 2>&1 || fail "could not send F5 to Tiko GUI profile"
if wait_for_result /tmp/tiko-f5-gui-result.txt TIKO_GUI_F5_OK; then
	:
else
	wait_status=$?
	if [[ "$wait_status" -eq 2 ]]; then
		if wait "$editor_pid"; then editor_status=0; else editor_status=$?; fi
		fail "GUI editor exited with status $editor_status before the program wrote its result"
	fi
	fail "GUI program did not write its result before timeout"
fi
check_no_terminal_window || fail "GUI F5 opened a terminal window"
gui_windows="$(count_terminal_windows)"
[[ "$gui_windows" -eq 0 ]] || fail "GUI F5 opened $gui_windows terminal window(s)"
printf 'visible_terminal_windows=%s\n' "$gui_windows" > "$OUTPUT_DIR/gui-window-check.txt"
echo "PASS GUI program marker; terminal windows=$gui_windows"
cp /tmp/tiko-f5-gui-result.txt "$OUTPUT_DIR/gui-result.txt"
stop_editor

"$FBC_BIN" -version > "$OUTPUT_DIR/freebasic-version.txt"
cat > "$OUTPUT_DIR/F5-results.txt" <<EOF
Tiko Editor F5 qualification
Target: ${TIKO_TARGET_LABEL:-native Unix}
FreeBASIC: $(head -n 1 "$OUTPUT_DIR/freebasic-version.txt")
Console F5: result marker passed; visible XTerm windows: $console_windows
GUI F5: result marker passed; visible XTerm windows: $gui_windows
RunViaTerminal=0 for both profiles
EOF

echo "PASS: Tiko F5 console opens a terminal; GUI F5 does not"

# end of test-linux-f5.sh
