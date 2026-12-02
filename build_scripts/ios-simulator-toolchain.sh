#!/bin/bash
# Project: FreeBASIC iOS toolchain
# File: ios-simulator-toolchain.sh
# Purpose: Build the target runtime and provide a compiler launcher.
# Responsibilities: Keep the Simulator and device libraries separate and
# route the Darwin C backend through the selected iOS SDK.

set -euo pipefail

# The build places these two names in its tools directory. fbc invokes them
# for C generation, assembly, and linking, quoting each argument as usual.
case "${0##*/}" in
    ios-simulator-cc|ios-simulator-as|ios-device-cc|ios-device-as)
        arguments=()
        linking=1
        audio=0
        while [[ $# != 0 ]]; do
            case "$1" in
                -mmacosx-version-min=*) shift; continue ;;
                -S|-c|-E|-M|-MM|-dM|--version|-dumpmachine) linking=0 ;;
                -lsfx|-lsfxmt) audio=1 ;;
                -framework)
                    # The host driver appends AppKit for gfxlib3. The
                    # iOS archive uses the UIKit view adapter.
                    if [[ "${2:-}" == AppKit ]]; then
                        arguments+=(-framework UIKit -framework GameController)
                        shift 2
                        continue
                    fi
                    if [[ "${2:-}" == CoreAudio ]]; then shift 2; continue; fi
                    ;;
            esac
            arguments+=("$1")
            shift
        done
        if [[ "${0##*/}" == *-as ]]; then
            arguments=(-x assembler -c "${arguments[@]}")
        elif [[ "$linking" == 1 && -n "${FBC_IOS_RUNTIME:-}" ]]; then
            # Unit suites and other BASIC constructors need the runtime
            # initialized before their Mach-O initialization functions run.
            arguments=("$FBC_IOS_RUNTIME/fbrt0.o" "${arguments[@]}")
            if [[ "$audio" == 1 ]]; then
                arguments+=(-framework AudioToolbox -framework CoreMIDI -framework CoreFoundation)
            fi
        fi
        exec /usr/bin/xcrun --sdk "$FBC_IOS_SDK_NAME" clang \
            -target "$FBC_IOS_TRIPLE" "${arguments[@]}"
        ;;
esac

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "$(uname -m)" in
    arm64) host_arch=arm64 ;;
    x86_64) host_arch=x86_64 ;;
    *) echo "An Apple silicon or Intel Mac is required." >&2; exit 1 ;;
esac
. "$root/build_scripts/ios-simulator-xcode.sh"
fb_ios_select_xcode
sdk=$fb_ios_sdk
build="$root/build/$fb_ios_build-$fb_ios_arch-$fb_ios_minimum"
tools="$build/tools"
runtime="$build/lib/freebasic/$fb_ios_fbc_target"
host_fbc=${FBC_IOS_HOST_COMPILER:-"$root/bin/fbc"}
export FBC_IOS_SDK_NAME="$fb_ios_sdk_name" FBC_IOS_TRIPLE="$fb_ios_triple"

case "${1:-}" in
    build)
        [[ $# == 1 ]] || exit 2
        mkdir -p "$tools" "$build/empty-pkgconfig" "$build/include"
        ln -sfn "$root/inc" "$build/include/freebasic"
        ln -sfn "$root/build_scripts/ios-simulator-toolchain.sh" "$tools/$fb_ios_build-cc"
        ln -sfn "$root/build_scripts/ios-simulator-toolchain.sh" "$tools/$fb_ios_build-as"
        # The iOS SDKs omit development headers for the optional ncurses
        # console and FFI providers.
        export PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$build/empty-pkgconfig"
        cd "$root"
        "${MAKE:-gmake}" -j"${JOBS:-4}" rtlib gfxlib3 sfxlib HAVE_PREREQS_MK= BUILD_ROOT="$build" \
            HOST_TRIPLET="$host_arch-apple-darwin" TARGET_TRIPLET="$fb_ios_arch-apple-darwin" \
            CC="$tools/$fb_ios_build-cc" AS="$tools/$fb_ios_build-as" \
            DARWIN_CLANG="$tools/$fb_ios_build-cc" DARWIN_SDKROOT="$sdk" \
            DARWIN_DEPLOYMENT_TARGET= FB_IOS=1 DISABLE_NCURSES=1 DISABLE_FFI=1
        if [[ "$fb_ios_build" = ios-simulator ]]; then
            /usr/bin/xcrun --sdk "$fb_ios_sdk_name" clang -target "$fb_ios_triple" \
                -isysroot "$sdk" "$root/tests/ios/simulator-run.c" -o "$tools/simulator-run"
        fi
        ;;
    run)
        if [[ "$fb_ios_build" != ios-simulator ]]; then
            echo "fbc-ios --run requires the Simulator target." >&2
            exit 2
        fi
        [[ $# -ge 3 && -x "$tools/simulator-run" ]] || exit 2
        device=$2
        executable=$3
        shift 3
        if [[ "$executable" != /* ]]; then executable="$PWD/$executable"; fi
        exec /usr/bin/xcrun simctl spawn "$device" "$tools/simulator-run" "$PWD" "$executable" "$@"
        ;;
    fbc)
        shift
        if [[ ! -x "$tools/$fb_ios_build-cc" || ! -f "$runtime/libfbmt.a" ]]; then
            echo "The $fb_ios_build runtime is missing. Build it first or install the current fbc-ios package." >&2
            exit 1
        fi
        use_graphics=0
        for argument in "$@"; do
            case "$argument" in
                -gfx3) use_graphics=1 ;;
            esac
        done
        if [[ "$use_graphics" == 1 ]]; then
            set -- -l fbgfx3mt "$@"
        fi
        if [[ "$fb_ios_build" = ios-simulator ]]; then
            set -- -d __FB_IOS_SIMULATOR__ "$@"
        fi
        # The compiler uses a shell for compiler queries. Keep the tool names
        # in PATH so an installation directory with spaces survives those calls.
        export PATH="$tools:$PATH"
        export SDKROOT="$sdk" GCC="$fb_ios_build-cc" CLANG="$fb_ios_build-cc"
        export AS="$fb_ios_build-as" AR="$(/usr/bin/xcrun --sdk "$fb_ios_sdk_name" --find ar)"
        export FBC_IOS_RUNTIME="$runtime"
        # The normal Darwin linker adds macOS-only defaults. Use the
        # isolated SDK and runtime while reusing the Mach-O C ABI.
        exec "$host_fbc" -prefix "$build" -target "$fb_ios_fbc_target" -gen gcc -mt \
            -d __FB_IOS__ -nodeflibs -l fbmt -l sfxmt "$@"
        ;;
    *)
        echo "Usage: $0 build | fbc [compiler options] | run DEVICE EXECUTABLE [ARGS...]" >&2
        exit 2
        ;;
esac

# end of ios-simulator-toolchain.sh
