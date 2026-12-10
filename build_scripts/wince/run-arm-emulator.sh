#!/usr/bin/env bash
#
# Project: FreeBASIC Windows CE ARM emulator runner
# -------------------------------------------------
#
# File: build_scripts/wince/run-arm-emulator.sh
#
# Purpose:
#
#     Boot the pinned ARM Windows CE image in CERF, optionally launching one
#     executable from the guest-additions shared folder.
#
# Responsibilities:
#
#     - start CERF in the pinned Wine/Xvfb container
#     - wait for the Windows CE shell before interacting with it
#     - optionally open CERF's guest Task Manager and launch the requested
#       program
#     - hide the Task Manager as soon as the launch request is submitted
#     - preserve an emulator log and final screenshot
#     - stop Wine and Xvfb before the container exits
#
# This file intentionally does NOT contain:
#
#     - Windows CE ROM or CERF download logic
#     - FreeBASIC compilation rules
#     - guest test-result interpretation
#     - MIPS Windows CE emulator support
#
# Automation model:
#
#     CERF guest additions expose the host share as "\Storage Card".  Their
#     Task Manager starts a guest process without relying on a desktop shell
#     command line, which keeps this runner useful across Windows CE images
#     with different shell configurations.
#

set -euo pipefail
trap 'echo "ERROR: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

##############################################################################
# Defaults
##############################################################################

SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

EMULATOR_IMAGE="${WINCE_EMULATOR_IMAGE:-freebasic-wince-emulator:noble}"
CERF_ROOT="${WINCE_CERF_ROOT:-$ROOT/out/wince/emulator/cerf}"
PROGRAM="wince-emulator-runner.exe"
PROGRAM_ARGUMENTS=""
COMPLETION_FILE=""
LOG_STEM="wm6-arm-program"
OPEN_FILE=""
BOOT_SECONDS=24
RUN_SECONDS=12
BOOT_ONLY=0
SEND_F5=0
COMPILE_BRIDGE=0
F5_DELAY_SECONDS=10
BRIDGE_COMPILER=""
CEGCC_DOCKER_MOUNT=()
BRIDGE_COMPILER_HOST="${WINCE_TIKO_BRIDGE_COMPILER:-$ROOT/out/wince/tiko-refresh-20261206/cross-sdk-r5/FreeBASIC-1.20.6-r5-wince-arm-cross-linux-x86_64/bin/fbc-wince-arm}"
BRIDGE_TOOL_PREFIX="${WINCE_TIKO_BRIDGE_TOOL_PREFIX:-/opt/cegcc-arm/bin/arm-mingw32ce-}"
BRIDGE_SCRIPT="${WINCE_TIKO_BRIDGE_SCRIPT:-/repo/build_scripts/wince/tiko-fbc-host-bridge.py}"
BRIDGE_RELATIVE_ROOT="${WINCE_TIKO_BRIDGE_RELATIVE_ROOT:-tiko-refresh-20261206/Tiko}"
CEGCC_HOST_ROOT="${WINCE_TIKO_CEGCC_ROOT:-}"

##############################################################################
# Helpers
##############################################################################

die() {
    echo "ERROR: $*" >&2
    exit 1
}

require_value() {
    local option="$1"
    local value="${2-}"

    [ -n "$value" ] || die "$option requires a value"
}

usage() {
    cat <<EOF
Usage: ./build_scripts/wince/run-arm-emulator.sh [options]

Options:
  --program PATH     Executable in CERF's share folder. A relative subpath
                     is allowed, for example oma/OMA-Behold/OMA-Behold.exe.
                     Default: wince-emulator-runner.exe
  --arguments TEXT   Command-line arguments passed to the guest executable.
  --open-file PATH   Open a source file in Tiko after launch, using CERF input.
  --completion NAME  Shared file whose appearance ends the run wait early.
  --log-stem NAME    Base name for the CERF log and screenshot.
                     Default: wm6-arm-program
  --boot-seconds N   Shell initialization wait. Default: 24
  --run-seconds N    Guest execution wait. Default: 12
  --send-f5          Send F5 to the guest after launching the program.
                     Wait 10 seconds after launch before sending the key.
  --compile-bridge   Cross-compile guest F5 requests through the mounted
                     local FreeBASIC and CeGCC packages.
  --boot-only        Capture the booted shell and exit without launching a
                     guest executable.
  -h, --help         Show this help.

The CERF tree defaults to out/wince/emulator/cerf. Override it with
WINCE_CERF_ROOT and override the container image with WINCE_EMULATOR_IMAGE.
The host compiler bridge can use package contents by setting
WINCE_TIKO_BRIDGE_COMPILER, WINCE_TIKO_CEGCC_ROOT,
WINCE_TIKO_BRIDGE_SCRIPT, and WINCE_TIKO_BRIDGE_RELATIVE_ROOT.
WINCE_TIKO_BRIDGE_COMPILER is a repository path; the other bridge paths are
interpreted inside the emulator container.
The bridge can use packaged tools by setting WINCE_TIKO_BRIDGE_COMPILER to the
host-side fbc-wince-arm path, WINCE_TIKO_CEGCC_ROOT to its CeGCC directory,
WINCE_TIKO_BRIDGE_SCRIPT to the guest-share script path, and
WINCE_TIKO_BRIDGE_RELATIVE_ROOT to the Tiko package directory under the share.
EOF
}

##############################################################################
# Command-line parsing
##############################################################################

while [ "$#" -gt 0 ]; do
    case "$1" in
        --program)
            require_value "$1" "${2-}"
            PROGRAM="$2"
            shift 2
            ;;
        --arguments)
            require_value "$1" "${2-}"
            PROGRAM_ARGUMENTS="$2"
            shift 2
            ;;
        --open-file)
            require_value "$1" "${2-}"
            OPEN_FILE="$2"
            shift 2
            ;;
        --completion)
            require_value "$1" "${2-}"
            COMPLETION_FILE="$2"
            shift 2
            ;;
        --log-stem)
            require_value "$1" "${2-}"
            LOG_STEM="$2"
            shift 2
            ;;
        --boot-seconds)
            require_value "$1" "${2-}"
            BOOT_SECONDS="$2"
            shift 2
            ;;
        --run-seconds)
            require_value "$1" "${2-}"
            RUN_SECONDS="$2"
            shift 2
            ;;
        --boot-only)
            BOOT_ONLY=1
            shift
            ;;
        --send-f5)
            SEND_F5=1
            shift
            ;;
        --compile-bridge)
            COMPILE_BRIDGE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

[[ "$PROGRAM" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ ]] ||
	die "--program must be a relative path using letters, digits, dot, underscore, and hyphen"
IFS='/' read -r -a PROGRAM_COMPONENTS <<< "$PROGRAM"
for component in "${PROGRAM_COMPONENTS[@]}"; do
	case "$component" in
		.|..)
			die "--program path must not contain . or .. components"
			;;
	esac
done

case "$PROGRAM_ARGUMENTS" in
    *$'\n'*|*$'\r'*)
        die "--arguments must not contain line breaks"
        ;;
esac
case "$OPEN_FILE" in
    *$'\n'*|*$'\r'*) die "--open-file must not contain line breaks" ;;
esac

case "$COMPLETION_FILE" in
    "")
        ;;
    */*|*\\*|.|..)
        die "--completion must be one file name from the CERF share folder"
        ;;
esac

case "$LOG_STEM" in
    ""|*[!A-Za-z0-9._-]*)
        die "--log-stem may contain only letters, digits, dot, underscore, and hyphen"
        ;;
esac

for seconds in "$BOOT_SECONDS" "$RUN_SECONDS"; do
    case "$seconds" in
        ""|*[!0-9]*|0)
            die "wait durations must be positive integers"
            ;;
    esac
done

##############################################################################
# Host-side validation
##############################################################################

command -v docker >/dev/null 2>&1 || die "docker is required"
[ -d "$CERF_ROOT" ] || die "CERF directory not found: $CERF_ROOT"
[ -f "$CERF_ROOT/cerf.exe" ] || die "CERF executable not found"
[ -f "$CERF_ROOT/roms-wince-arm.bin" ] || die "Windows CE ARM ROM not found"
[ -d "$CERF_ROOT/share" ] || die "CERF guest-additions share is not prepared"
if [ "$COMPILE_BRIDGE" -eq 1 ]; then
    [ -x "$BRIDGE_COMPILER_HOST" ] ||
        die "Windows CE ARM host compiler is missing: $BRIDGE_COMPILER_HOST"
    case "$BRIDGE_COMPILER_HOST" in
        "$ROOT"/*)
            BRIDGE_COMPILER="/repo/${BRIDGE_COMPILER_HOST#"$ROOT"/}"
            ;;
        *)
            die "host compiler must be below the repository root: $BRIDGE_COMPILER_HOST"
            ;;
    esac
    if [ -n "$CEGCC_HOST_ROOT" ]; then
        [ -d "$CEGCC_HOST_ROOT" ] ||
            die "packaged CeGCC toolchain is missing: $CEGCC_HOST_ROOT"
        [ -x "$CEGCC_HOST_ROOT/bin/arm-mingw32ce-gcc" ] ||
            die "packaged CeGCC ARM compiler is missing"
        CEGCC_DOCKER_MOUNT=(-v "$CEGCC_HOST_ROOT:/opt/cegcc-arm:ro")
    else
        CEGCC_DOCKER_MOUNT=()
    fi
fi
if [ "$BOOT_ONLY" -eq 0 ]; then
	[ -f "$CERF_ROOT/share/$PROGRAM" ] ||
		die "guest executable not found: $CERF_ROOT/share/$PROGRAM"
fi

mkdir -p "$CERF_ROOT/logs"

##############################################################################
# Containerized emulator session
##############################################################################

docker run --rm -i \
    -v "$CERF_ROOT:/cerf" \
    -v "$ROOT:/repo:ro" \
    -v "$ROOT/out/wince:/wince:ro" \
    "${CEGCC_DOCKER_MOUNT[@]}" \
    -e DISPLAY=:99 \
    -e WINCE_TIKO_BRIDGE_COMPILER="${BRIDGE_COMPILER:-}" \
    -e WINCE_TIKO_BRIDGE_TOOL_PREFIX="$BRIDGE_TOOL_PREFIX" \
    -e WINCE_TIKO_BRIDGE_SCRIPT="$BRIDGE_SCRIPT" \
    -e WINCE_TIKO_BRIDGE_RELATIVE_ROOT="$BRIDGE_RELATIVE_ROOT" \
    "$EMULATOR_IMAGE" \
    bash -s -- "$PROGRAM" "$LOG_STEM" "$BOOT_SECONDS" "$RUN_SECONDS" \
	"$PROGRAM_ARGUMENTS" "$COMPLETION_FILE" "$BOOT_ONLY" "$SEND_F5" \
	"$F5_DELAY_SECONDS" "$OPEN_FILE" "$COMPILE_BRIDGE" <<'CONTAINER_SCRIPT'
set -euo pipefail

program="$1"
log_stem="$2"
boot_seconds="$3"
run_seconds="$4"
program_arguments="$5"
completion_file="$6"
boot_only="$7"
send_f5="$8"
f5_delay_seconds="$9"
open_file="${10}"
compile_bridge="${11}"
xvfb_pid=""
wine_pid=""
bridge_pid=""

cleanup() {
    local attempt

    if [ -n "$bridge_pid" ] && kill -0 "$bridge_pid" 2>/dev/null; then
        kill "$bridge_pid" 2>/dev/null || true
        wait "$bridge_pid" 2>/dev/null || true
    fi

    if [ -n "$wine_pid" ] && kill -0 "$wine_pid" 2>/dev/null; then
        kill "$wine_pid" 2>/dev/null || true
        for attempt in 1 2 3 4 5; do
            if ! kill -0 "$wine_pid" 2>/dev/null; then
                break
            fi
            sleep 1
        done
        if kill -0 "$wine_pid" 2>/dev/null; then
            kill -KILL "$wine_pid" 2>/dev/null || true
        fi
        wait "$wine_pid" 2>/dev/null || true
    fi

    if [ -n "$xvfb_pid" ] && kill -0 "$xvfb_pid" 2>/dev/null; then
        kill "$xvfb_pid" 2>/dev/null || true
        wait "$xvfb_pid" 2>/dev/null || true
    fi
}

trap cleanup EXIT

Xvfb :99 -screen 0 1280x1024x24 >/tmp/wince-xvfb.log 2>&1 &
xvfb_pid="$!"
export WINEPREFIX=/wine

wine 'Z:\cerf\cerf.exe' \
    --board-id=devemu \
    '--rom-primary=Z:\cerf\roms-wince-arm.bin' \
    --guest-additions \
    '--share-folder=Z:\cerf\share' \
    --boot=cold \
    --log=CERF,CAUTION,NKDBG,GUEST,GUEST_HOST \
    "--log-file=Z:\cerf\logs\\${log_stem}.log" \
    >/tmp/wince-wine.log 2>&1 &
wine_pid="$!"

main_window=""
for attempt in $(seq 1 45); do
    main_window="$(xdotool search --name 'CERF' 2>/dev/null | tail -n 1 || true)"
    if [ -n "$main_window" ]; then
        break
    fi
    sleep 1
done

if [ -z "$main_window" ]; then
    cat /tmp/wince-wine.log >&2
    echo "ERROR: CERF window did not appear" >&2
    exit 1
fi

sleep "$boot_seconds"

# A boot-only run deliberately stops here.  It is useful for validating a ROM
# and board pairing without allowing a guest executable to affect the result.
if [ "$boot_only" -eq 1 ]; then
    import -window "$main_window" "/cerf/logs/${log_stem}.png"
    exit 0
fi

if [ "$compile_bridge" -eq 1 ]; then
    python3 "$WINCE_TIKO_BRIDGE_SCRIPT" \
        --share /cerf/share \
        --relative-root "$WINCE_TIKO_BRIDGE_RELATIVE_ROOT" \
        --compiler "$WINCE_TIKO_BRIDGE_COMPILER" \
        --tool-prefix "$WINCE_TIKO_BRIDGE_TOOL_PREFIX" \
        >"/cerf/logs/${log_stem}-fbc-bridge.log" 2>&1 &
    bridge_pid="$!"
fi

# CERF 6.7 places Task Manager in the Guest Additions status icon menu.
# The icon stays 91 pixels from the right edge and 11 pixels from the bottom
# of the emulator window.  Use absolute coordinates because the popup menu is
# a separate window outside the guest client coordinate space.
main_geometry="$(xdotool getwindowgeometry --shell "$main_window")"
main_x="$(printf '%s\n' "$main_geometry" | sed -n 's/^X=//p')"
main_y="$(printf '%s\n' "$main_geometry" | sed -n 's/^Y=//p')"
main_width="$(printf '%s\n' "$main_geometry" | sed -n 's/^WIDTH=//p')"
main_height="$(printf '%s\n' "$main_geometry" | sed -n 's/^HEIGHT=//p')"
for value in "$main_x" "$main_y" "$main_width" "$main_height"; do
	case "$value" in
		""|*[!0-9]*)
			echo "ERROR: unable to read CERF window geometry" >&2
			exit 1
			;;
	esac
done

guest_additions_x=$((main_x + main_width - 91))
guest_additions_y=$((main_y + main_height - 11))
xdotool mousemove "$guest_additions_x" "$guest_additions_y" click 3
sleep 1
xdotool mousemove "$((guest_additions_x + 50))" \
	"$((guest_additions_y + 37))" click 1
sleep 3

task_window="$(xdotool search --name 'Task Manager' 2>/dev/null | tail -n 1 || true)"
if [ -z "$task_window" ]; then
    echo "ERROR: CERF guest Task Manager did not appear" >&2
    exit 1
fi

task_height="$(xdotool getwindowgeometry --shell "$task_window" |
    sed -n 's/^HEIGHT=//p')"
case "$task_height" in
    ""|*[!0-9]*)
        echo "ERROR: unable to read Task Manager geometry" >&2
        exit 1
        ;;
esac

# The Run edit control occupies the bottom row of the guest Task Manager.
run_y=$((task_height - 31))
guest_program_path="${program//\//\\}"
guest_command="\\Storage Card\\${guest_program_path}"
if [ -n "$program_arguments" ]; then
    guest_command="$guest_command $program_arguments"
fi
xdotool mousemove --window "$task_window" 160 "$run_y" click 1 2>/dev/null
xdotool key --window "$task_window" ctrl+a 2>/dev/null
xdotool type --window "$task_window" --delay 15 \
    "$guest_command" 2>/dev/null
xdotool key --window "$task_window" Return 2>/dev/null
sleep 1
printf '%s\n' "$guest_command" >"/cerf/logs/${log_stem}.command"
import -window "$task_window" "/cerf/logs/${log_stem}-task.png"

# The host-side Task Manager is only a launch bridge.  Leaving it mapped
# obscures the guest display and can flash through framebuffer updates.
xdotool windowunmap "$task_window" 2>/dev/null
xdotool windowactivate "$main_window" 2>/dev/null || true

if [ -n "$open_file" ]; then
	open_directory="${open_file%\\*}"
	open_leaf="${open_file##*\\}"
	if [ "$open_directory" = "$open_file" ] || [ -z "$open_leaf" ]; then
		echo "ERROR: --open-file must name a file with a directory" >&2
		exit 1
	fi
	sleep 8
	xdotool mousemove --window "$main_window" 24 56 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	sleep 1
	xdotool mousemove --window "$main_window" 80 107 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	sleep 2
	import -window "$main_window" "/cerf/logs/${log_stem}-open-dialog.png" || true
	# Tiko's Windows CE file dialog uses separate location and filename fields.
	xdotool mousemove --window "$main_window" 300 143 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	xdotool key --window "$main_window" ctrl+a 2>/dev/null
	xdotool type --window "$main_window" --delay 50 "$open_directory" 2>/dev/null
	sleep 3
	import -window "$main_window" "/cerf/logs/${log_stem}-open-location.png" || true
	xdotool mousemove --window "$main_window" 600 143 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	sleep 2
	import -window "$main_window" "/cerf/logs/${log_stem}-open-folder.png" || true
	case "${open_leaf,,}" in
		gui.bas|console.bas) ;;
		*)
			echo "ERROR: CE file-dialog automation supports gui.bas and console.bas" >&2
			exit 1
			;;
	esac
	# Selecting a fixed row breaks when a prior compile leaves an EXE in the
	# directory. Use the dialog's Name field so the requested source stays exact.
	xdotool mousemove --window "$main_window" 400 419 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	xdotool key --window "$main_window" ctrl+a 2>/dev/null
	xdotool type --window "$main_window" --delay 50 "$open_leaf" 2>/dev/null
	sleep 1
	import -window "$main_window" "/cerf/logs/${log_stem}-open-selected.png" || true
	xdotool mousemove --window "$main_window" 492 473 2>/dev/null
	xdotool mousedown 1 2>/dev/null
	sleep 0.2
	xdotool mouseup 1 2>/dev/null
	sleep 3
	printf '%s\n' "$open_file" > "/cerf/logs/${log_stem}.open-file"
fi

if [ "$send_f5" -eq 1 ]; then
	sleep "$f5_delay_seconds"
	xdotool windowactivate "$main_window" 2>/dev/null || true
	xdotool key --window "$main_window" F5 2>/dev/null
	printf 'F5 sent after %s seconds\n' "$f5_delay_seconds" \
		> "/cerf/logs/${log_stem}.f5"
fi

if [ -n "$completion_file" ]; then
    for attempt in $(seq 1 "$run_seconds"); do
        if [ -f "/cerf/share/$completion_file" ]; then
            break
        fi
        sleep 1
    done

	if [ ! -f "/cerf/share/$completion_file" ]; then
		import -window "$main_window" "/cerf/logs/${log_stem}.png" || true
		if [ -f "/cerf/share/oma.trace" ]; then
			echo "INFO: guest checkpoint: $(tr -d '\r\n' < /cerf/share/oma.trace)" >&2
		fi
		echo "ERROR: guest completion file did not appear: $completion_file" >&2
		exit 1
	fi
else
    sleep "$run_seconds"
fi
import -window "$main_window" "/cerf/logs/${log_stem}.png"
CONTAINER_SCRIPT

# end of build_scripts/wince/run-arm-emulator.sh
