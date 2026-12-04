#!/usr/bin/env bash
#
# Project: FreeBASIC Tiko Editor qualification
# ---------------------------------------------
#
# File: linux-container-entry.sh
#
# Purpose:
#
#     Build, package, install, and F5-test Tiko inside one Linux platform
#     container using FreeBASIC packages built from this repository.
#
# Responsibilities:
#
#     * install the target's local FreeBASIC package and Tiko build tools
#     * stage the local Tiko source without its bundled binary toolchains
#     * build Tiko and create a target-labelled Linux package
#     * install that package and run console and GUI F5 smoke programs
#
# This file intentionally does NOT choose matrix rows or manage Docker.
#

set -euo pipefail

: "${FBC_FAMILY:?FBC_FAMILY is required}"
: "${FBC_DISTRO:?FBC_DISTRO is required}"
: "${FBC_RELEASE:?FBC_RELEASE is required}"
: "${FBC_ARCH:?FBC_ARCH is required}"
: "${FBC_PACKAGE_DIR:?FBC_PACKAGE_DIR is required}"
: "${TIKO_TARGET_LABEL:?TIKO_TARGET_LABEL is required}"

die() {
	echo "ERROR: $*" >&2
	exit 1
}

install_test_tools_deb() {
	DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		bash gcc g++ make procps python3 xz-utils xvfb xdotool xterm x11-utils \
		libx11-dev libxext-dev libxpm-dev libxrandr-dev libxrender-dev \
		libgl-dev libglu1-mesa-dev libgl1-mesa-dri
}

install_freebasic_deb() {
	local compiler_package bindings_package runtime_package
	compiler_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name "freebasic_*_${FBC_ARCH}.deb" -print -quit)"
	bindings_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-bindings_*_all.deb' -print -quit)"
	runtime_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-runtime_*_all.deb' -print -quit)"
	[[ -n "$compiler_package" && -n "$bindings_package" && -n "$runtime_package" ]] || \
		die "FreeBASIC Debian packages are incomplete in $FBC_PACKAGE_DIR"
	apt-get update -qq
	DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		"$compiler_package" "$bindings_package" "$runtime_package"
	install_test_tools_deb
}

install_freebasic_apk() {
	local compiler_package
	compiler_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-*.apk' ! -name '*-doc-*.apk' -print -quit)"
	[[ -n "$compiler_package" ]] || die "FreeBASIC APK not found in $FBC_PACKAGE_DIR"
	apk update
	apk add --no-cache --allow-untrusted "$compiler_package"
	apk add --no-cache bash gcc g++ make procps python3 xz xvfb xdotool xterm \
		xorg-server mesa mesa-gl mesa-dri-gallium glu libx11-dev libxext-dev \
		libxpm-dev libxrandr-dev libxrender-dev
}

install_freebasic_rpm() {
	local compiler_package
	compiler_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-1.20.6-1.*.rpm' -print -quit)"
	[[ -n "$compiler_package" ]] || die "FreeBASIC RPM not found in $FBC_PACKAGE_DIR"
	if command -v zypper >/dev/null 2>&1; then
		zypper --non-interactive refresh
		zypper --non-interactive install --allow-unsigned-rpm "$compiler_package" \
			bash gcc gcc-c++ make procps python3 xz xorg-x11-server-Xvfb xdotool xterm \
			xorg-x11-utils libX11-devel libXext-devel libXpm-devel libXrandr-devel \
			libXrender-devel Mesa-libGL-devel Mesa-libGLU-devel Mesa-dri-drivers
	else
		dnf install -y "$compiler_package" bash gcc gcc-c++ make procps-ng python3 xz \
			xorg-x11-server-Xvfb xdotool xterm xorg-x11-utils libX11-devel \
			libXext-devel libXpm-devel libXrandr-devel libXrender-devel \
			mesa-libGL-devel mesa-libGLU-devel mesa-dri-drivers
	fi
}

install_freebasic_arch() {
	local compiler_package
	compiler_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-1.20.6-1-*.pkg.tar.*' -print -quit)"
	[[ -n "$compiler_package" ]] || die "FreeBASIC Arch package not found in $FBC_PACKAGE_DIR"
	pacman -Sy --noconfirm
	pacman -U --noconfirm "$compiler_package"
	pacman -S --noconfirm --needed bash gcc make procps-ng python xz xorg-server-xvfb \
		xdotool xterm xorg-xdpyinfo libx11 libxext libxpm libxrandr libxrender \
		mesa glu
}

install_freebasic_slack() {
	local compiler_package
	compiler_package="$(find "$FBC_PACKAGE_DIR" -maxdepth 1 -type f \
		-name 'freebasic-*.txz' -print -quit)"
	[[ -n "$compiler_package" ]] || die "FreeBASIC Slackware package not found in $FBC_PACKAGE_DIR"
	installpkg "$compiler_package"
	command -v slackpkg >/dev/null 2>&1 || \
		die "Slackware base image does not provide slackpkg for X11 test dependencies"
	slackpkg update
	slackpkg install xorg-server xterm procps python3 xz xdotool
}

case "$FBC_FAMILY" in
	deb) install_freebasic_deb ;;
	apk) install_freebasic_apk ;;
	rpm) install_freebasic_rpm ;;
	archlinux) install_freebasic_arch ;;
	slackware) install_freebasic_slack ;;
	*) die "unsupported Linux package family: $FBC_FAMILY" ;;
esac

fbc -version

mkdir -p /tmp/tiko-source
tar -C /tiko \
	--exclude='./.git' \
	--exclude='./bin' \
	--exclude='./toolchains' \
	--exclude='./screenshots' \
	--exclude='./tests' \
	--exclude='./tools' \
	-cf - . | tar -C /tmp/tiko-source -xf -

cd /tmp/tiko-source
# QEMU's instruction emulation makes GCC optimization prohibitively slow on
# the large generated C unit.  Keep FreeBASIC's own -O2 setting and disable
# only GCC optimization for emulated builds; native builds retain GCC -O2.
if [[ "$(uname -m)" != "x86_64" ]]; then
	export TIKO_GCC_OPT_LEVEL=0
fi
./_compile.sh 2>&1 | tee /out/tiko-build.log

python3 /repo/build_scripts/tiko-patches/package-linux.py \
	--source-root /tmp/tiko-source \
	--output-dir /out \
	--distro "$FBC_DISTRO" \
	--release "$FBC_RELEASE" \
	--arch "$FBC_ARCH"

archive_name="Tiko-Editor-1.3.2-linux-${FBC_DISTRO}-${FBC_RELEASE}-${FBC_ARCH}.tar.xz"
cd /out
sha256sum -c "${archive_name}.sha256"
mkdir -p /tmp/tiko-package
tar -xJf "$archive_name" -C /tmp/tiko-package
package_root="/tmp/tiko-package/${archive_name%.tar.xz}"
"$package_root/install.sh" /opt/tiko-editor

export TIKO_APP=/usr/local/bin/tiko-editor
export TIKO_DEFAULT_SETTINGS=/opt/tiko-editor/tiko_native.ini
export TIKO_TEST_OUTPUT=/out/evidence
export TIKO_TEST_CONFIG_HOME=/tmp/tiko-test-config
export TIKO_TEST_HOME=/tmp/tiko-test-home
export TIKO_TARGET_LABEL
bash /repo/build_scripts/tiko-patches/test-linux-f5.sh

# end of linux-container-entry.sh
