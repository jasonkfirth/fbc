#!/bin/bash
# Project: FreeBASIC iOS Simulator qualification
# File: ios-simulator-smoke.sh
# Purpose: Build and launch a UIKit app containing a FreeBASIC-generated object.
# Responsibilities: Select the simulator SDK, build the mixed-language probe,
# install it on a chosen simulator, and verify the recorded result.
# Runtime, graphics, and application qualification require later probes.

set -euo pipefail

if [[ $# != 1 ]]; then
    echo "Usage: FBC=/path/to/fbc $0 SIMULATOR_UDID" >&2
    exit 2
fi

if [[ "$(uname -s)" != Darwin ]]; then
    echo "Run this probe on macOS with Xcode and an installed iOS Simulator runtime." >&2
    exit 1
fi

device=$1
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
compiler=${FBC:-"$root/bin/fbc"}
if ! compiler_path=$(command -v -- "$compiler"); then
    echo "FreeBASIC compiler executable not found: $compiler" >&2
    exit 1
fi
compiler=$compiler_path
if [[ "$compiler" != /* ]]; then compiler="$PWD/$compiler"; fi
if ! sdk=$(xcrun --sdk iphonesimulator --show-sdk-path) || [[ ! -d "$sdk" ]]; then
    echo "Select a full Xcode installation with the iOS Simulator SDK." >&2
    exit 1
fi
devices=$(xcrun simctl list devices available)
if [[ "$devices" != *"($device)"* ]]; then
    echo "The requested simulator is unavailable. Use a UDID from xcrun simctl list devices available." >&2
    exit 1
fi

case "$(uname -m)" in
    arm64) arch=arm64; fbc_target=darwin-aarch64 ;;
    x86_64) arch=x86_64; fbc_target=darwin-x86_64 ;;
    *) echo "Unsupported simulator host architecture." >&2; exit 1 ;;
esac

minimum=${IOS_SIMULATOR_DEPLOYMENT_TARGET:-15.0}
if [[ ! "$minimum" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "IOS_SIMULATOR_DEPLOYMENT_TARGET must be a dotted iOS version." >&2
    exit 2
fi
triple="$arch-apple-ios$minimum-simulator"
stage=$(mktemp -d "${TMPDIR:-/tmp}/fbc-ios-probe.XXXXXXXX")
bundle_id="org.freebasic.simulator-probe.${stage##*.}"
installed=0
cleanup() {
    if [[ "$installed" == 1 ]]; then
        xcrun simctl uninstall "$device" "$bundle_id" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT

app="$stage/FreeBASIC Probe.app"
mkdir -p "$app"
cp "$root/tests/ios/simulator-probe.bas" "$stage/simulator-probe.bas"
# The current Darwin HLC emitter provides the C ABI. Clang assigns the
# iOS Simulator Mach-O platform when it compiles the emitted C.
(cd "$stage" && "$compiler" -target "$fbc_target" -gen gcc -r simulator-probe.bas)
xcrun --sdk iphonesimulator clang -target "$triple" -isysroot "$sdk" -fno-builtin \
    -c "$stage/simulator-probe.c" -o "$stage/simulator-probe.o"
xcrun --sdk iphonesimulator clang -target "$triple" -isysroot "$sdk" -fobjc-arc \
    -framework UIKit "$root/tests/ios/simulator-probe.m" "$stage/simulator-probe.o" \
    -o "$app/FreeBASICProbe"

cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleExecutable</key><string>FreeBASICProbe</string>
    <key>CFBundleName</key><string>FreeBASIC Probe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
    <key>MinimumOSVersion</key><string>$minimum</string>
    <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneConfigurationName</key><string>FreeBASIC Probe</string>
                    <key>UISceneDelegateClassName</key><string>FbcProbeSceneDelegate</string>
                </dict>
            </array>
        </dict>
    </dict>
</dict>
</plist>
PLIST

plutil -lint "$app/Info.plist"
codesign --force --sign - "$app"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
installed=1
xcrun simctl launch "$device" "$bundle_id"
data=$(xcrun simctl get_app_container "$device" "$bundle_id" data)
result_path="$data/Library/Caches/freebasic-probe.txt"

# The launch service returns before UIApplication has created its scene.
for ((attempt = 1; attempt <= 30; attempt++)); do
    if [[ -f "$result_path" ]]; then
        result=$(cat "$result_path")
        printf '%s\n' "$result"
        if [[ "$result" == "FreeBASIC result: 43" ]]; then exit 0; fi
        exit 1
    fi
    sleep 1
done
echo "The simulator app did not record a FreeBASIC result within 30 seconds." >&2
exit 1

# end of ios-simulator-smoke.sh
