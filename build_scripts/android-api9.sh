#!/usr/bin/env bash
# Project: FreeBASIC Android tools
# File: android-api9.sh
# Purpose: Build the Gingerbread runtime or package a FreeBASIC program.
# Responsibilities: Select the source tree tools and isolate legacy archives.
# This script does not download SDKs or manage the emulator.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export ANDROID_HOME=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/android-sdk}}
export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.1.12297006}
export ANDROID_NDK_R15C=${ANDROID_NDK_R15C:-$ANDROID_HOME/legacy/android-ndk-r15c}
export FBANDROID_PREFIX="$root"
export FBANDROID_COMPILER=${FBANDROID_COMPILER:-$root/out/android-api9/fbc-android-compiler}
export FBANDROID_API9_CC="$root/build_scripts/android-api9-clang"
export FBANDROID_LIBDIR="$root/lib/freebasic/android-arm-api9"

case "${1:-}" in
compiler)
	cd "$root"
	mkdir -p out/android-api9
	exec make -j"${JOBS:-4}" compiler-android FBC="$root/bin/fbc" \
		BUILD_FBC="$root/bin/fbc" FBC_ANDROID_EXE="$FBANDROID_COMPILER"
	;;
runtime)
	# The directory override separates object files as well as libraries.
	# Reusing android-arm here could mix API 9 and API 26 imports.
	cd "$root"
	bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
	cc="$FBANDROID_API9_CC"
	triple=armv7a-linux-androideabi
	lib=lib/freebasic/android-arm-api9
	exec make -j"${JOBS:-4}" TARGET_TRIPLET="$triple" TARGET="$triple" MULTILIB= \
		FBTARGET_DIR_OVERRIDE=android-arm-api9 BUILD_PREFIX= \
		CC="$cc" CXX="$cc" CLANG="$cc" AS="$cc" LD="$cc" \
		AR="$bin/llvm-ar" RANLIB="$bin/llvm-ranlib" \
		FBC="$root/bin/fbc" BUILD_FBC="$root/bin/fbc" \
		BUILD_FBC_TARGET=android-arm BUILD_FBC_BUILDPREFIX= \
		CPPFLAGS= CFLAGS=-O2 CXXFLAGS=-O2 LDFLAGS= \
		"$lib/fbrt0pic.o" "$lib"/lib{fb,fbrt,fbgfx,sfx}{,mt}pic.a
	;;
filenames|resolver|fbctests|examples)
	exec "$root/build_scripts/android-api9-tests.py" "$@"
	;;
mesa)
	exec bash "$root/build_scripts/android-api9-mesa.sh"
	;;
apk)
	shift
	exec "$root/src/tools/android/fbc-android" --target android-arm \
		--api 9 --min-api 9 --target-api 9 "$@"
	;;
*)
	echo "Usage: $0 compiler | runtime | mesa | filenames | resolver | fbctests | examples | apk [fbc-android options] program.bas" >&2
	exit 2
	;;
esac

# end of android-api9.sh
