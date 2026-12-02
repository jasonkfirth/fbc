#!/bin/bash
# Project: FreeBASIC package installers
# File: install-fbc-ios.sh
# Purpose: Install a local fbc-ios package or download it from a release URL.
# Xcode setup is delegated to the installed command.

set -euo pipefail

usage()
{
    printf 'Usage: %s [PACKAGE.pkg | https://RELEASE/PACKAGE.pkg]\n' "${0##*/}"
}

if [[ "${1:-}" = --help ]]; then usage; exit 0; fi
if [[ $# -gt 1 ]]; then usage >&2; exit 2; fi
if [[ "$(uname -s)" != Darwin ]]; then
    echo "install-fbc-ios: Use this installer on macOS." >&2
    exit 1
fi

if [[ $# -eq 1 ]]; then
    package=$1
else
    directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
    packages=("$directory"/freebasic-ios-*-macos-"$(uname -m)".pkg)
    if [[ ${#packages[@]} -ne 1 || ! -f "${packages[0]}" ]]; then
        echo "Place this script beside one fbc-ios package or supply a package path or URL." >&2
        exit 2
    fi
    package=${packages[0]}
fi

if [[ "$package" = https://* ]]; then
    temporary=$(mktemp -d "${TMPDIR:-/tmp}/fbc-ios-install.XXXXXXXX")
    trap 'rm -rf -- "$temporary"' EXIT
    /usr/bin/curl --proto '=https' --proto-redir '=https' -fLsS "$package" -o "$temporary/freebasic-ios.pkg"
    package="$temporary/freebasic-ios.pkg"
fi
if [[ ! -f "$package" ]]; then
    printf 'install-fbc-ios: Package not found: %s\n' "$package" >&2
    exit 1
fi

if [[ "$(id -u)" = 0 ]]; then
    /usr/sbin/installer -pkg "$package" -target /
else
    sudo /usr/sbin/installer -pkg "$package" -target /
fi

if ! /usr/local/bin/fbc-ios --setup; then
    echo "fbc-ios is installed. Run fbc-ios --setup after completing the step above."
fi

# end of install-fbc-ios.sh
