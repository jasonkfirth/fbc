#!/bin/bash
# Project: FreeBASIC iOS packaging
# File: ios-simulator-moltenvk.sh
# Purpose: Build the pinned upstream MoltenVK framework for the selected target.
# Responsibilities: Resolve host build tools and print the framework path used
# by ios-simulator-app.sh.
# This script does not install the framework into system directories.

set -euo pipefail

if [[ $# != 1 ]]; then
    echo "Usage: $0 BUILD_DIRECTORY" >&2
    exit 2
fi
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/build_scripts/ios-simulator-xcode.sh"
fb_ios_select_xcode
if [[ "$fb_ios_build" = ios-device ]]; then
    build_target=ios
    slice=ios-arm64
else
    build_target=iossim
    slice='ios-*-simulator'
fi
if ! command -v cmake >/dev/null || ! command -v ninja >/dev/null; then
    if ! command -v brew >/dev/null; then
        echo "Install CMake and Ninja, or provide Homebrew to install them." >&2
        exit 1
    fi
    brew install cmake ninja >&2
fi
mkdir -p "$1"
cd "$1"
if [[ ! -d MoltenVK/.git ]]; then
    git clone --quiet --depth 1 --branch v1.4.2 \
        https://github.com/KhronosGroup/MoltenVK.git MoltenVK
fi
cd MoltenVK
if [[ "$(git rev-parse HEAD)" != db66022459ffb663aa2b50f6b018bc2e124f5edf ]]; then
    echo "MoltenVK checkout does not match the pinned release." >&2
    exit 1
fi
./fetchDependencies "--$build_target" >&2
make "$build_target" >&2

framework=$(find "$PWD/Package/Release/MoltenVK/dynamic" \
    -path "*/$slice/MoltenVK.framework" -type d -print -quit)
test -n "$framework"
fb_ios_check_framework "$framework"
printf '%s\n' "$framework"

# end of ios-simulator-moltenvk.sh
