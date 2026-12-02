#!/bin/bash
# Project: FreeBASIC iOS toolchain
# File: ios-simulator-xcode.sh
# Purpose: Resolve the iOS target and select the matching Apple SDK.
# The helpers use the current process environment for Xcode selection.

fb_ios_configure_target()
{
    case "${FBC_IOS_TARGET:-simulator}" in
        simulator)
            fb_ios_sdk_name=iphonesimulator
            fb_ios_build=ios-simulator
            fb_ios_arch=${IOS_SIMULATOR_ARCH:-$(uname -m)}
            fb_ios_minimum=${IOS_SIMULATOR_DEPLOYMENT_TARGET:-15.0}
            fb_ios_platform=iPhoneSimulator
            fb_ios_macho_platform=IOSSIMULATOR
            fb_ios_triple_suffix=-simulator
            ;;
        device)
            fb_ios_sdk_name=iphoneos
            fb_ios_build=ios-device
            fb_ios_arch=arm64
            fb_ios_minimum=${IOS_DEVICE_DEPLOYMENT_TARGET:-15.0}
            fb_ios_platform=iPhoneOS
            fb_ios_macho_platform=IOS
            fb_ios_triple_suffix=
            ;;
        *)
            echo "fbc-ios: Choose simulator or device as the iOS target." >&2
            return 2
            ;;
    esac
    case "$fb_ios_arch" in
        arm64) fb_ios_fbc_target=darwin-aarch64 ;;
        x86_64) fb_ios_fbc_target=darwin-x86_64 ;;
        *) echo "fbc-ios: Unsupported architecture $fb_ios_arch." >&2; return 2 ;;
    esac
    if [[ ! "$fb_ios_minimum" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        echo "fbc-ios: The deployment target must be a dotted iOS version." >&2
        return 2
    fi
    fb_ios_triple="$fb_ios_arch-apple-ios$fb_ios_minimum$fb_ios_triple_suffix"
}

fb_ios_find_sdk()
{
    fb_ios_sdk=$(/usr/bin/xcrun --sdk "$fb_ios_sdk_name" --show-sdk-path 2>/dev/null) &&
        [[ -d "$fb_ios_sdk" ]]
}

fb_ios_select_xcode()
{
    fb_ios_configure_target || return
    if fb_ios_find_sdk; then
        return 0
    fi

    # The host can keep Command Line Tools selected for its macOS builds.
    # An explicit DEVELOPER_DIR always takes precedence.
    if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
        if fb_ios_find_sdk; then
            return 0
        fi
    fi

    printf 'fbc-ios needs full Xcode with the %s SDK. Install Xcode and run setup again.\n' \
        "$fb_ios_platform" >&2
    cat >&2 <<'EOF'
Get Xcode at https://developer.apple.com/xcode/
Open Xcode once to finish its initial setup.
If you installed it in a custom location, set DEVELOPER_DIR to its Contents/Developer directory.
EOF
    return 1
}

fb_ios_check_framework()
{
    local info
    info=$(/usr/bin/xcrun vtool -arch "$fb_ios_arch" -show-build "$1/MoltenVK") &&
        printf '%s\n' "$info" | awk -v wanted="$fb_ios_macho_platform" \
            '$1 == "platform" && $2 == wanted { matched = 1 } END { exit !matched }'
}

fb_ios_has_runtime()
{
    /usr/bin/xcrun simctl list runtimes iOS 2>/dev/null |
        awk '/com\.apple\.CoreSimulator\.SimRuntime\.iOS-/ && !/unavailable/ { ready = 1 }
             END { exit !ready }'
}

# end of ios-simulator-xcode.sh
