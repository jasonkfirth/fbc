#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor qualification
# ---------------------------------------------
#
# File: test-linux-f5.sh
#
# Purpose:
#
#     Verify a Linux Tiko package by building and running a small console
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
		window_id="$(xdotool search --name "$title" 2>/dev/null | tail -n 1 || true)"
		if [[ -n "$window_id" ]]; then
			return 0
		fi
		sleep 1
	done
	return 1
}

wait_for_result() {
	local result_file="$1"
	local expected_text="$2"
	local attempt
	local editor_state
	for ((attempt = 0; attempt < WAIT_SECONDS; attempt++)); do
		if [[ -f "$result_file" ]] && grep -Fxq "$expected_text" "$result_file"; then
			return 0
		fi
		if [[ -n "${editor_pid:-}" ]]; then
			editor_state="$(ps -p "$editor_pid" -o stat= 2>/dev/null || true)"
			if [[ -z "$editor_state" || "$editor_state" == Z* ]]; then
				return 2
			fi
		fi
		sleep 1
	done
	return 1
}

close_windows() {
	local window_id
	for window_id in $(xdotool search --class XTerm 2>/dev/null || true); do
		xdotool windowclose "$window_id" >/dev/null 2>&1 || true
	done
}

count_windows_by_class() {
	local window_ids
	window_ids="$(xdotool search --class "$1" 2>/dev/null || true)"
	if [[ -z "$window_ids" ]]; then
		echo 0
	else
		printf '%s\n' "$window_ids" | wc -l
	fi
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

require_tool Xvfb
require_tool xdotool
require_tool xterm
require_tool fbc
require_tool grep
require_tool sed
require_tool python3
require_tool ps
[[ -x "$APP" ]] || fail "installed Tiko executable not found: $APP"
mkdir -p "$OUTPUT_DIR" "$CONFIG_HOME/tiko-editor"
trap cleanup EXIT

export DISPLAY="$DISPLAY_NUMBER"
export LIBGL_ALWAYS_SOFTWARE=1
export XDG_CONFIG_HOME="$CONFIG_HOME"
export HOME="${TIKO_TEST_HOME:-/tmp/tiko-f5-home}"
mkdir -p "$HOME"

Xvfb "$DISPLAY" -screen 0 "$DISPLAY_RESOLUTION" -nolisten tcp -ac \
	>"$OUTPUT_DIR/xvfb.log" 2>&1 &
xvfb_pid=$!
sleep 2
kill -0 "$xvfb_pid" 2>/dev/null || fail "Xvfb did not start"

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
sed -i -e 's/^RestoreSession=.*/RestoreSession=0/' \
	-e 's/^RunViaTerminal=.*/RunViaTerminal=0/' "$settings_file"

python3 -c 'from pathlib import Path; Path("/tmp/tiko-f5-console-result.txt").unlink(missing_ok=True); Path("/tmp/tiko-f5-gui-result.txt").unlink(missing_ok=True)'

sed -i 's/^ActiveBuildProfile=.*/ActiveBuildProfile=native-console-release/' "$settings_file"
"$APP" "$OUTPUT_DIR/console.bas" >"$OUTPUT_DIR/console-editor.log" 2>&1 &
editor_pid=$!
wait_for_window "Tiko" || fail "console test source did not open in Tiko"
xdotool key --window "$window_id" --clearmodifiers F5 \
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
console_windows="$(count_windows_by_class XTerm)"
[[ "$console_windows" -gt 0 ]] || fail "console F5 did not open an XTerm window"
printf 'visible_xterm_windows=%s\n' "$console_windows" > "$OUTPUT_DIR/console-window-check.txt"
echo "PASS console program marker; XTerm windows=$console_windows"
cp /tmp/tiko-f5-console-result.txt "$OUTPUT_DIR/console-result.txt"
stop_editor
close_windows

sed -i 's/^ActiveBuildProfile=.*/ActiveBuildProfile=native-gui-release/' "$settings_file"
"$APP" "$OUTPUT_DIR/gui.bas" >"$OUTPUT_DIR/gui-editor.log" 2>&1 &
editor_pid=$!
wait_for_window "Tiko" || fail "GUI test source did not open in Tiko"
xdotool key --window "$window_id" --clearmodifiers F5 \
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
gui_windows="$(count_windows_by_class XTerm)"
[[ "$gui_windows" -eq 0 ]] || fail "GUI F5 opened $gui_windows XTerm window(s)"
printf 'visible_xterm_windows=%s\n' "$gui_windows" > "$OUTPUT_DIR/gui-window-check.txt"
echo "PASS GUI program marker; XTerm windows=$gui_windows"
cp /tmp/tiko-f5-gui-result.txt "$OUTPUT_DIR/gui-result.txt"
stop_editor

fbc -version > "$OUTPUT_DIR/freebasic-version.txt"
cat > "$OUTPUT_DIR/F5-results.txt" <<EOF
Tiko Editor Linux F5 qualification
Target: ${TIKO_TARGET_LABEL:-unspecified}
FreeBASIC: $(head -n 1 "$OUTPUT_DIR/freebasic-version.txt")
Console F5: result marker passed; visible XTerm windows: $console_windows
GUI F5: result marker passed; visible XTerm windows: $gui_windows
RunViaTerminal=0 for both profiles
EOF

echo "PASS: Tiko F5 console opens a terminal; GUI F5 does not"

# end of test-linux-f5.sh
