#!/system/bin/sh
##############################################################################
# build-android-program.sh
#
# Build a universal FreeBASIC NativeActivity library from one source file.
# Tiko calls this script with its on-device FreeBASIC compiler and Clang
# wrapper. The finished libraries are inserted into a prebuilt APK template
# by AndroidApkExporter.java.
##############################################################################

set -eu

if [ "$#" -lt 4 ]; then
	printf '%s\n' "usage: build-android-program.sh source build-directory gui gfx3 [compiler-options...]" >&2
	exit 2
fi

source_file=$1
build_directory=$2
gui_mode=$3
gfx3_mode=$4
shift 4

: "${TIKO_FBC:?TIKO_FBC is not set}"
: "${CLANG:?CLANG is not set}"
: "${LD:?LD is not set}"
: "${TIKO_ANDROID_TOOLCHAIN_DIR:?TIKO_ANDROID_TOOLCHAIN_DIR is not set}"
: "${TIKO_ANDROID_APK_BUILDER_DIR:?TIKO_ANDROID_APK_BUILDER_DIR is not set}"

if [ ! -f "$source_file" ]; then
	printf 'source file does not exist: %s\n' "$source_file" >&2
	exit 2
fi

if [ "$gui_mode" != 0 ] && [ "$gui_mode" != 1 ]; then
	printf '%s\n' "gui mode must be 0 or 1" >&2
	exit 2
fi

if [ "$gfx3_mode" != 0 ] && [ "$gfx3_mode" != 1 ]; then
	printf '%s\n' "gfxlib3 mode must be 0 or 1" >&2
	exit 2
fi

source_name=${source_file##*/}
module_name=${source_name%.*}

build_abi() {
	abi=$1
	target=$2
	triplet=$3
	arch=$4
	shift 4
	if [ "$gfx3_mode" = 1 ]; then
		set -- "$@" -gfx3
	fi

	target_root="${TIKO_ANDROID_TOOLCHAIN_DIR%/*}/$abi"
	runtime_directory="$target_root/freebasic/lib/freebasic/$target"
	include_directory="$target_root/freebasic/include/freebasic-android"
	freebasic_include="$target_root/freebasic/inc"
	app_source="$TIKO_ANDROID_APK_BUILDER_DIR/fb_android_app.c"
	api=${TIKO_ANDROID_APK_API:-24}
	output_directory="$build_directory/$abi"
	object_directory="$output_directory/objects"
	c_source="$object_directory/$module_name.c"
	program_object="$object_directory/$module_name.o"
	activity_object="$object_directory/fb_android_app.o"
	program_library="$output_directory/libfreebasicapp.so"

	[ -d "$runtime_directory" ] || {
		printf 'FreeBASIC runtime is missing for %s\n' "$target" >&2
		return 1
	}
	[ -f "$app_source" ] || {
		printf 'Android NativeActivity source is missing: %s\n' "$app_source" >&2
		return 1
	}
	mkdir -p "$object_directory"

	TIKO_ANDROID_TOOLCHAIN_DIR="$target_root" \
	TIKO_ANDROID_FBC_TARGET="$target" \
	TIKO_ANDROID_CLANG_TARGET="${triplet}${api}" \
	TMPDIR="$object_directory" \
	GCC="$CLANG" CLANG="$CLANG" AS="$CLANG" LD="$LD" \
		"$TIKO_FBC" \
		-prefix "$target_root/freebasic" \
		-target "$triplet" \
		-arch "$arch" \
		-gen gcc \
		-r -pic \
		-entry fb_android_program_main \
		-m "$module_name" \
		-i "$freebasic_include" \
		-i "$include_directory" \
		-p "$runtime_directory" \
		"$@" \
		-o "$c_source" \
		"$source_file"

	TIKO_ANDROID_TOOLCHAIN_DIR="$target_root" \
	TIKO_ANDROID_CLANG_TARGET="${triplet}${api}" \
	TMPDIR="$object_directory" \
		"$CLANG" \
		-fPIC -DANDROID -D__FB_ANDROID__ \
		-Wno-unused-variable -Wno-unused-function \
		-I"$include_directory" \
		-c "$c_source" -o "$program_object"

	TIKO_ANDROID_TOOLCHAIN_DIR="$target_root" \
	TIKO_ANDROID_CLANG_TARGET="${triplet}${api}" \
	TMPDIR="$object_directory" \
		"$CLANG" \
		-fPIC -DANDROID -DFB_ANDROID_KEYBOARD_ENABLED=1 \
		-DFB_ANDROID_DEFAULT_GUI="$gui_mode" \
		-I"$include_directory" \
		-c "$app_source" -o "$activity_object"

	startup_object="$runtime_directory/fbrt0pic.o"
	[ -f "$startup_object" ] || {
		printf 'FreeBASIC Android startup object is missing for %s\n' "$target" >&2
		return 1
	}

	if [ "$gfx3_mode" = 1 ]; then
		graphics_library="$runtime_directory/libfbgfx3pic.a"
	else
		graphics_library="$runtime_directory/libfbgfxpic.a"
	fi

	[ -f "$graphics_library" ] || {
		printf 'FreeBASIC graphics runtime is missing for %s\n' "$target" >&2
		return 1
	}

	set -- -shared \
		-Wl,-z,defs \
		-Wl,-soname,libfreebasicapp.so \
		-o "$program_library" \
		"$activity_object" "$startup_object" "$program_object" \
		-Wl,--start-group "$runtime_directory/libfbpic.a"
	if [ -f "$runtime_directory/libfbrtpic.a" ]; then
		set -- "$@" "$runtime_directory/libfbrtpic.a"
	fi
	if [ -f "$runtime_directory/libsfxpic.a" ]; then
		set -- "$@" "$runtime_directory/libsfxpic.a"
	fi
	set -- "$@" \
		-Wl,--whole-archive "$graphics_library" -Wl,--no-whole-archive \
		-Wl,--end-group \
		-Wl,--wrap=exit \
		-llog -landroid -lEGL -lGLESv2 -lOpenSLES -ldl -lm
	if [ "$gfx3_mode" = 1 ]; then
		set -- "$@" -lEGL -lGLESv3
	fi

	TIKO_ANDROID_TOOLCHAIN_DIR="$target_root" \
	TIKO_ANDROID_CLANG_TARGET="${triplet}${api}" \
	TMPDIR="$object_directory" \
		"$CLANG" "$@"

	[ -s "$program_library" ] || {
		printf 'Android program library was not created for %s\n' "$target" >&2
		return 1
	}
}

build_abi armeabi-v7a android-arm armv7a-linux-androideabi armv7a "$@"
build_abi arm64-v8a android-aarch64 aarch64-linux-android aarch64 "$@"
build_abi x86_64 android-x86_64 x86_64-linux-android x86_64 "$@"

# end of build-android-program.sh
