#!/usr/bin/env bash

set -euo pipefail
trap 'echo "ERROR: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

##############################################################################
# build-android-program-template.sh
#
# Build the small universal NativeActivity APK used by Tiko's on-device
# program exporter. Tiko replaces the three placeholder program libraries and
# signs the completed APK on the device.
##############################################################################

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)"
OUTPUT="${1:-$ROOT/out/tiko/android-program-template/freebasic-program-template.apk}"
WORK_DIR="$(dirname "$OUTPUT")"

ANDROID_HOME="${ANDROID_HOME:-/usr/lib/android-sdk}"
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/28.0.13004108}"
FBANDROID_PREFIX="${FBANDROID_PREFIX:-/usr}"
FBANDROID_TEMPLATE="${FBANDROID_TEMPLATE:-$ROOT/src/tools/android}"

mkdir -p "$WORK_DIR"
source_file="$WORK_DIR/freebasic-program-template.bas"
cat > "$source_file" <<'EOF'
' Tiko replaces this small placeholder library before signing an exported APK.
Print "This FreeBASIC APK template has not been replaced."
EOF

ANDROID_HOME="$ANDROID_HOME" \
ANDROID_SDK_ROOT="$ANDROID_SDK_ROOT" \
ANDROID_NDK_HOME="$ANDROID_NDK_HOME" \
FBANDROID_PREFIX="$FBANDROID_PREFIX" \
FBANDROID_TEMPLATE="$FBANDROID_TEMPLATE" \
	"$ROOT/src/tools/android/fbc-android" \
	--universal \
	--api 26 \
	--min-api 24 \
	--target-api 31 \
	--package org.freebasic.tikoprogram \
	--label "FreeBASIC Program" \
	"$source_file" \
	-x "$OUTPUT"

"$ANDROID_HOME/build-tools/29.0.3/aapt" list "$OUTPUT" | \
	grep -Fx "lib/armeabi-v7a/libfreebasicapp.so" >/dev/null
"$ANDROID_HOME/build-tools/29.0.3/aapt" list "$OUTPUT" | \
	grep -Fx "lib/arm64-v8a/libfreebasicapp.so" >/dev/null
"$ANDROID_HOME/build-tools/29.0.3/aapt" list "$OUTPUT" | \
	grep -Fx "lib/x86_64/libfreebasicapp.so" >/dev/null

echo "$OUTPUT"

# end of build-android-program-template.sh
