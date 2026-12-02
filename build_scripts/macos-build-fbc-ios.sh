#!/bin/bash
# Project: FreeBASIC macOS packages
# File: macos-build-fbc-ios.sh
# Purpose: Package the standalone fbc-ios toolchain for Simulator and devices.
# The package carries FreeBASIC and MoltenVK. Apple supplies the SDK and Simulator.

set -euo pipefail

die()
{
    printf 'macos-build-fbc-ios: %s\n' "$*" >&2
    exit 1
}

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
if [[ "${1:-}" = --help ]]; then
    cat <<'EOF'
Usage: macos-build-fbc-ios.sh [OUTPUT_DIRECTORY]

The default output directory is out/macOS/<arch>.
Set FBC_IOS_HOST_COMPILER to the native macOS FreeBASIC compiler (default bin/fbc).
Set IOS_SIMULATOR_MOLTENVK_FRAMEWORK to reuse a Simulator framework and
IOS_SIMULATOR_MOLTENVK_LICENSE to its accompanying license file.
Set IOS_DEVICE_MOLTENVK_FRAMEWORK and IOS_DEVICE_MOLTENVK_LICENSE to reuse a
device framework. Both frameworks must come from the same MoltenVK release.
Set FBC_IOS_INSTALLER_IDENTITY to sign the macOS installer.
EOF
    exit 0
fi
[[ $# -le 1 ]] || die "Supply at most one output directory."
[[ "$(uname -s)" = Darwin ]] || die "The package must be built on macOS."

arch=$(uname -m)
case "$arch" in
    arm64|x86_64) ;;
    *) die "Unsupported Mac architecture: $arch" ;;
esac
export IOS_SIMULATOR_ARCH="$arch"
deployment=${IOS_SIMULATOR_DEPLOYMENT_TARGET:-15.0}
device_deployment=${IOS_DEVICE_DEPLOYMENT_TARGET:-15.0}
version=$(awk '$1 == "FBVERSION" { print $3; exit }' "$root/mk/version.mk")
revision=$(awk '$1 == "REV" { print $3; exit }' "$root/mk/version.mk")
[[ -n "$version" && -n "$revision" ]] || die "The FreeBASIC release version is missing."

host_fbc=${FBC_IOS_HOST_COMPILER:-$root/bin/fbc}
[[ -x "$host_fbc" ]] || die "Build FreeBASIC for macOS or set FBC_IOS_HOST_COMPILER."
/usr/bin/lipo -verify_arch "$arch" "$host_fbc"
compiler_version=$("$host_fbc" -version)
[[ "$compiler_version" = *"Version $version"* ]] || die "Expected FreeBASIC $version."

. "$root/build_scripts/ios-simulator-xcode.sh"
export FBC_IOS_TARGET=simulator
fb_ios_select_xcode
output=${1:-$root/out/macOS/$arch}
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd -P)

stage=$(mktemp -d "$output/.fbc-ios-stage.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
payload="$stage/payload"
tools="$payload/usr/local/lib/freebasic-ios"
mkdir -p "$payload/usr/local/bin" "$tools/bin" "$tools/build_scripts" \
    "$tools/frameworks/device" "$tools/licenses" "$tools/src/gfxlib3/drivers/ios"

# Keep the compiler libraries and Mach-O frameworks in target-specific paths.
# The Simulator layout also remains readable by earlier fbc-ios launchers.
stage_target()
(
    export FBC_IOS_TARGET="$1"
    fb_ios_select_xcode
    local framework="$2" license="$3" framework_dir="$4" license_name="$5"
    local runtime="build/$fb_ios_build-$fb_ios_arch-$fb_ios_minimum"
    local runtime_lib="$runtime/lib/freebasic/$fb_ios_fbc_target"
    local moltenvk_build tool

    "$root/build_scripts/ios-simulator-toolchain.sh" build
    if [[ -z "$framework" ]]; then
        moltenvk_build="$root/build/fbc-ios-moltenvk/$arch/$FBC_IOS_TARGET"
        framework=$("$root/build_scripts/ios-simulator-moltenvk.sh" "$moltenvk_build")
        license="$moltenvk_build/MoltenVK/Package/Release/LICENSE"
    fi
    [[ -f "$framework/MoltenVK" && -f "$license" ]] ||
        die "Supply a MoltenVK $FBC_IOS_TARGET framework and its distribution license."
    fb_ios_check_framework "$framework" ||
        die "MoltenVK must target $fb_ios_platform on $fb_ios_arch."

    mkdir -p "$tools/$runtime/include" "$tools/$runtime/tools" "$tools/$runtime_lib"
    ln -s ../../../inc "$tools/$runtime/include/freebasic"
    for tool in "$fb_ios_build-cc" "$fb_ios_build-as"; do
        ln -s ../../../build_scripts/ios-simulator-toolchain.sh "$tools/$runtime/tools/$tool"
    done
    if [[ "$FBC_IOS_TARGET" = simulator ]]; then
        /usr/bin/install -m 755 "$root/$runtime/tools/simulator-run" "$tools/$runtime/tools/simulator-run"
    fi
    /usr/bin/install -m 644 "$root/$runtime_lib/"*.a "$root/$runtime_lib/"*.o \
        "$root/$runtime_lib/"*.x "$tools/$runtime_lib/"
    /usr/bin/ditto "$framework" "$tools/frameworks/$framework_dir/MoltenVK.framework"
    /usr/bin/install -m 644 "$license" "$tools/licenses/$license_name"
)

/usr/bin/install -m 755 "$host_fbc" "$tools/bin/fbc-host"
/usr/bin/install -m 755 "$root/src/tools/ios/fbc-ios" "$tools/bin/fbc-ios"
/usr/bin/install -m 755 "$root/build_scripts/ios-simulator-app.sh" \
    "$root/build_scripts/ios-simulator-toolchain.sh" "$root/build_scripts/ios-simulator-xcode.sh" \
    "$tools/build_scripts/"
ln -s ../lib/freebasic-ios/bin/fbc-ios "$payload/usr/local/bin/fbc-ios"
printf '%s %s %s\n' "$arch" "$deployment" "$device_deployment" > "$tools/package-target"
/usr/bin/ditto "$root/inc" "$tools/inc"
stage_target simulator "${IOS_SIMULATOR_MOLTENVK_FRAMEWORK:-}" \
    "${IOS_SIMULATOR_MOLTENVK_LICENSE:-}" . MoltenVK-LICENSE.txt
stage_target device "${IOS_DEVICE_MOLTENVK_FRAMEWORK:-}" \
    "${IOS_DEVICE_MOLTENVK_LICENSE:-}" device MoltenVK-device-LICENSE.txt
/usr/bin/install -m 644 "$root/src/gfxlib3/drivers/ios/gfx3_app_main.m" \
    "$root/src/gfxlib3/drivers/ios/gfx3_ios.h" "$tools/src/gfxlib3/drivers/ios/"
/usr/bin/install -m 644 "$root/doc/gpl.txt" "$root/doc/lgpl.txt" "$root/doc/fdl-1.2.txt" \
    "$root/THIRD_PARTY.md" "$tools/licenses/"
/usr/bin/install -m 644 "$root/src/tools/ios/readme.txt" "$tools/README.txt"
/usr/bin/install -m 755 "$root/build_scripts/repo-install/install-fbc-ios.sh" "$stage/install-fbc-ios.sh"

name="freebasic-ios-$version-$revision-macos-$arch"
flags=()
if [[ -n "${FBC_IOS_INSTALLER_IDENTITY:-}" ]]; then
    flags=(--sign "$FBC_IOS_INSTALLER_IDENTITY")
fi
/usr/bin/pkgbuild --root "$payload" --identifier org.freebasic.ios \
    --version "$version.$revision" --install-location / \
    ${flags[@]+"${flags[@]}"} "$stage/$name.pkg"
/usr/bin/tar --no-xattrs -cJf "$stage/$name.tar.xz" -C "$payload/usr/local" .
(
    cd "$stage"
    /usr/bin/shasum -a 256 "$name.pkg" "$name.tar.xz" install-fbc-ios.sh > fbc-ios-SHA256SUMS
)
mv "$stage/$name.pkg" "$stage/$name.tar.xz" "$stage/install-fbc-ios.sh" \
    "$stage/fbc-ios-SHA256SUMS" "$output/"
printf 'Created %s\n' "$output/$name.pkg" "$output/$name.tar.xz"

# end of macos-build-fbc-ios.sh
