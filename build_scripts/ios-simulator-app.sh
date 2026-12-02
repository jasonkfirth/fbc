#!/bin/bash
# Project: FreeBASIC iOS packaging
# File: ios-simulator-app.sh
# Purpose: Link a BASIC program with the UIKit scene launcher.
# Responsibilities: Generate app metadata, stage resources and MoltenVK,
# and apply the signing requested for the selected target.

set -euo pipefail

if [[ $# -lt 3 ]]; then
    echo "Usage: $0 BUNDLE_IDENTIFIER OUTPUT.app MAIN.bas [compiler options...]" >&2
    exit 2
fi
identifier=$1
output=$2
source=$3
shift 3
if [[ ! "$identifier" =~ ^[A-Za-z0-9]+([.-][A-Za-z0-9]+)+$ ]]; then
    echo "Invalid bundle identifier." >&2
    exit 2
fi
if [[ "$output" != *.app || -e "$output" || -L "$output" ]]; then
    echo "Choose a new output path ending in .app." >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/build_scripts/ios-simulator-xcode.sh"
fb_ios_select_xcode
identity=${IOS_DEVICE_SIGN_IDENTITY:-}
profile=${IOS_DEVICE_PROVISIONING_PROFILE:-}
entitlements=${IOS_DEVICE_ENTITLEMENTS:-}
if [[ -n "$identity$profile$entitlements" ]]; then
    if [[ "$fb_ios_build" != ios-device || -z "$identity" || "$identity" = - || ! -f "$profile" ||
          ( -n "$entitlements" && ! -f "$entitlements" ) ]]; then
        echo "Device signing requires a signing identity and a provisioning profile. Entitlements are optional." >&2
        exit 2
    fi
fi

mkdir -p "$(dirname -- "$output")"
stage=$(mktemp -d "$(dirname -- "$output")/.fbc-ios-app.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/FreeBASIC.app"
mkdir "$app"
if [[ -n "${IOS_SIMULATOR_RESOURCES:-}" ]]; then
    ditto "$IOS_SIMULATOR_RESOURCES" "$app/FBResources"
fi
if [[ "$fb_ios_build" = ios-device ]]; then
    framework=${IOS_DEVICE_MOLTENVK_FRAMEWORK:-}
else
    framework=${IOS_SIMULATOR_MOLTENVK_FRAMEWORK:-}
fi
if [[ -n "$framework" ]]; then
    if ! fb_ios_check_framework "$framework"; then
        echo "MoltenVK must match $fb_ios_platform ($fb_ios_arch)." >&2
        exit 1
    fi
    mkdir -p "$app/Frameworks"
    ditto "$framework" "$app/Frameworks/MoltenVK.framework"
fi

xcrun --sdk "$fb_ios_sdk_name" clang -target "$fb_ios_triple" \
    -isysroot "$fb_ios_sdk" -fobjc-arc -c "$root/src/gfxlib3/drivers/ios/gfx3_app_main.m" \
    -o "$stage/launcher.o"
main_name=${source##*/}
"$root/build_scripts/ios-simulator-toolchain.sh" fbc -gfx3 -mt \
    -m "${main_name%.bas}" -Wc -Dmain=fb_ios_basic_main \
    "$source" "$stage/launcher.o" "$@" -x "$app/FreeBASICApp"

cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>FreeBASICApp</string>
    <key>CFBundleName</key><string>FreeBASIC App</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$fb_ios_platform</string></array>
    <key>MinimumOSVersion</key><string>$fb_ios_minimum</string>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneConfigurationName</key><string>FreeBASIC</string>
                    <key>UISceneDelegateClassName</key><string>FBGfxIosSceneDelegate</string>
                </dict>
            </array>
        </dict>
    </dict>
</dict>
</plist>
PLIST
plutil -lint "$app/Info.plist"
if [[ "$fb_ios_build" = ios-simulator ]]; then
    if [[ -n "$framework" ]]; then
        codesign --force --sign - "$app/Frameworks/MoltenVK.framework"
    fi
    codesign --force --sign - "$app"
elif [[ -n "$identity" ]]; then
    /usr/bin/security cms -D -i "$profile" -o "$stage/profile.plist"
    plistbuddy=/usr/libexec/PlistBuddy
    allowed_app=$("$plistbuddy" -c 'Print :Entitlements:application-identifier' "$stage/profile.plist")
    app_id="${allowed_app%%.*}.$identifier"
    if [[ "$allowed_app" = *\* ]]; then
        allowed_prefix=${allowed_app%\*}
        if [[ "$app_id" != "$allowed_prefix"* ]]; then
            echo "The provisioning profile does not cover $identifier." >&2
            exit 1
        fi
    elif [[ "$app_id" != "$allowed_app" ]]; then
        echo "The provisioning profile does not cover $identifier." >&2
        exit 1
    fi
    if [[ -z "$entitlements" ]]; then
        # A wildcard profile authorizes a range of bundle IDs. The signature
        # always contains the concrete application ID for this bundle.
        entitlements="$stage/entitlements.plist"
        "$plistbuddy" -c "Add :application-identifier string $app_id" "$entitlements"
        if team=$("$plistbuddy" -c 'Print :Entitlements:com.apple.developer.team-identifier' "$stage/profile.plist" 2>/dev/null); then
            "$plistbuddy" -c "Add :com.apple.developer.team-identifier string $team" "$entitlements"
        fi
        if [[ "$("$plistbuddy" -c 'Print :Entitlements:get-task-allow' "$stage/profile.plist" 2>/dev/null || true)" = true ]]; then
            "$plistbuddy" -c 'Add :get-task-allow bool true' "$entitlements"
        fi
    elif [[ "$("$plistbuddy" -c 'Print :application-identifier' "$entitlements")" != "$app_id" ]]; then
        echo "The signing entitlements must identify $app_id." >&2
        exit 1
    fi
    cp "$profile" "$app/embedded.mobileprovision"
    if [[ -n "$framework" ]]; then
        codesign --force --sign "$identity" "$app/Frameworks/MoltenVK.framework"
    fi
    codesign --force --sign "$identity" --entitlements "$entitlements" "$app"
    codesign --verify --deep --strict "$app"
else
    echo "Device app built. Sign and provision it before installing on an iPhone or iPad."
fi
mv "$app" "$output"

# end of ios-simulator-app.sh
