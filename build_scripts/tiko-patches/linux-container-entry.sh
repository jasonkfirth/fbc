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
#     * build Tiko and create the target's native Linux package format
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

find_package() {
	local pattern="$1"
	local package_path
	for package_path in "$FBC_PACKAGE_DIR"/$pattern; do
		if [[ -f "$package_path" ]]; then
			[[ "$package_path" != *-doc-*.apk ]] || continue
			printf '%s\n' "$package_path"
			return 0
		fi
	done
	return 1
}

install_test_tools_deb() {
	DEBIAN_FRONTEND=noninteractive apt-get \
		-o APT::Keep-Downloaded-Packages=true \
		install -y --no-install-recommends \
		bash dpkg-dev gcc g++ make procps python3 xz-utils xvfb xdotool xterm x11-utils \
		libx11-dev libxext-dev libxpm-dev libxrandr-dev libxrender-dev \
		libgl-dev libglu1-mesa-dev libgl1-mesa-dri
}

install_freebasic_deb() {
	local compiler_package bindings_package runtime_package
	compiler_package="$(find_package "freebasic_*_${FBC_ARCH}.deb")"
	bindings_package="$(find_package 'freebasic-bindings_*_all.deb')"
	runtime_package="$(find_package 'freebasic-runtime_*_all.deb')"
	[[ -n "$compiler_package" && -n "$bindings_package" && -n "$runtime_package" ]] || \
		die "FreeBASIC Debian packages are incomplete in $FBC_PACKAGE_DIR"
	echo "Installing FreeBASIC for $FBC_ARCH on $(dpkg --print-architecture)"
	echo "Compiler package: $compiler_package"
	echo "Bindings package: $bindings_package"
	echo "Runtime package: $runtime_package"
	apt-get update -qq
	DEBIAN_FRONTEND=noninteractive apt-get \
		-o APT::Keep-Downloaded-Packages=true \
		install -y --no-install-recommends \
		"$compiler_package" "$bindings_package" "$runtime_package"
	install_test_tools_deb
}

install_freebasic_apk() {
	local compiler_package
	compiler_package="$(find_package 'freebasic-*.apk')"
	[[ -n "$compiler_package" ]] || die "FreeBASIC APK not found in $FBC_PACKAGE_DIR"
	apk update
	apk add --no-cache --allow-untrusted "$compiler_package"
	apk add --no-cache bash gcc g++ make procps python3 xz xvfb xdotool xterm \
		xorg-server mesa mesa-gl mesa-dri-gallium glu libx11-dev libxext-dev \
		libxpm-dev libxrandr-dev libxrender-dev
}

install_freebasic_rpm() {
	local compiler_package
	compiler_package="$(find_package 'freebasic-1.20.6-1.*.rpm')"
	[[ -n "$compiler_package" ]] || die "FreeBASIC RPM not found in $FBC_PACKAGE_DIR"
	if command -v zypper >/dev/null 2>&1; then
		zypper --non-interactive refresh
		zypper --non-interactive install --allow-unsigned-rpm "$compiler_package" \
			bash gcc gcc-c++ make procps python3 xz xorg-x11-server-Xvfb xdotool xterm \
			libX11-devel libXext-devel libXpm-devel libXrandr-devel \
			libXrender-devel Mesa-libGL-devel glu-devel Mesa-dri
	else
		if [[ "${TIKO_HOST_X11_TOOLS:-0}" == "1" ]]; then
			dnf install -y "$compiler_package" bash gcc gcc-c++ make procps-ng python3 xz \
				xterm xkbcomp xkeyboard-config libX11-devel libXext-devel libXpm-devel \
				libXtst-devel \
				libXrandr-devel libXrender-devel mesa-libGL-devel mesa-libGLU-devel \
				mesa-dri-drivers
		else
			dnf install -y "$compiler_package" bash gcc gcc-c++ make procps-ng python3 xz \
				xorg-x11-server-Xvfb xdotool xterm libX11-devel \
				libXext-devel libXpm-devel libXrandr-devel libXrender-devel \
				mesa-libGL-devel mesa-libGLU-devel mesa-dri-drivers
		fi
	fi
}

install_freebasic_arch() {
	local compiler_package
	compiler_package="$(find_package 'freebasic-1.20.6-1-*.pkg.tar.*')"
	[[ -n "$compiler_package" ]] || die "FreeBASIC Arch package not found in $FBC_PACKAGE_DIR"
	# Arch's sandbox relies on Landlock, which is unavailable on some Docker hosts.
	if ! grep -q '^[[:space:]]*DisableSandbox' /etc/pacman.conf; then
		sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf
	fi
	# These disposable images may lack an initialized Arch keyring.
	sed -i 's/^[[:space:]]*SigLevel[[:space:]]*=.*/SigLevel = Never/' /etc/pacman.conf
	pacman -Sy --noconfirm
	# Bring older Arch ARM base images onto the current ABI before FBC runs.
	pacman -Su --noconfirm \
		--overwrite 'usr/lib/libgcc_s.so*' \
		--overwrite 'usr/lib/libstdc++.so*' \
		--overwrite 'usr/lib/libcrypto.so*' --overwrite 'usr/lib/libssl.so*' \
		--overwrite 'usr/share/locale/*/LC_MESSAGES/libstdc++.mo' \
		--overwrite 'usr/lib/libasan.so*' --overwrite 'usr/lib/liblsan.so*' \
		--overwrite 'usr/lib/libtsan.so*' --overwrite 'usr/lib/libubsan.so*'
	pacman -U --noconfirm \
		--overwrite 'usr/lib/libgcc_s.so*' \
		--overwrite 'usr/lib/libstdc++.so*' \
		--overwrite 'usr/lib/libcrypto.so*' --overwrite 'usr/lib/libssl.so*' \
		--overwrite 'usr/share/locale/*/LC_MESSAGES/libstdc++.mo' \
		--overwrite 'usr/lib/libasan.so*' --overwrite 'usr/lib/liblsan.so*' \
		--overwrite 'usr/lib/libtsan.so*' --overwrite 'usr/lib/libubsan.so*' \
		"$compiler_package"
	pacman -S --noconfirm --needed \
		--overwrite 'usr/lib/libgcc_s.so*' \
		--overwrite 'usr/lib/libstdc++.so*' \
		--overwrite 'usr/lib/libcrypto.so*' --overwrite 'usr/lib/libssl.so*' \
		--overwrite 'usr/share/locale/*/LC_MESSAGES/libstdc++.mo' \
		--overwrite 'usr/lib/libasan.so*' --overwrite 'usr/lib/liblsan.so*' \
		--overwrite 'usr/lib/libtsan.so*' --overwrite 'usr/lib/libubsan.so*' \
		bash gcc make procps-ng python xz xorg-server-xvfb \
		xdotool xterm xorg-xdpyinfo libx11 libxext libxpm libxrandr libxrender \
		mesa glu
}

install_freebasic_slack() {
	local compiler_package llvm_compat_package llvm_compat_url llvm_compat_checksums
	local llvm_compat_name llvm_compat_checksum
	local slackpkg_main slackpkg_name slackpkg_series slackpkg_candidate
	local -a slack_test_packages slack_compiler_packages
	compiler_package="$(find_package 'freebasic-*.txz')"
	[[ -n "$compiler_package" ]] || die "FreeBASIC Slackware package not found in $FBC_PACKAGE_DIR"
	installpkg "$compiler_package"
	command -v slackpkg >/dev/null 2>&1 || \
		die "Slackware base image does not provide slackpkg for X11 test dependencies"
	# The minimal Slackware images omit the compiler and assembler toolchain.
	export TERM="${TERM:-xterm}"
	case "$FBC_ARCH" in
		x86_64)
			slackpkg_main=slackware64
			# Slackware64 has a separate mirror root. PKGMAIN selects the package
			# series inside that root, so the active mirror must also use it.
			case "$FBC_RELEASE" in
				current)
					sed -i -E '/^[[:space:]]*#/! s#slackware-current/#slackware64-current/#' \
						/etc/slackpkg/mirrors
					;;
				*)
					sed -i -E '/^[[:space:]]*#/! s#slackware-15\.0/#slackware64-15.0/#' \
						/etc/slackpkg/mirrors
					;;
			esac
			;;
		*) slackpkg_main=slackware ;;
	esac
	# Slackpkg may see the host architecture through uname in a 32-bit container.
	sed -i -E "s/^[[:space:]]*#?[[:space:]]*PKGMAIN=.*/PKGMAIN=$slackpkg_main/" \
		/etc/slackpkg/slackpkg.conf
	if ! grep -q '^[[:space:]]*PKGMAIN=' /etc/slackpkg/slackpkg.conf; then
		printf '\nPKGMAIN=%s\n' "$slackpkg_main" >> /etc/slackpkg/slackpkg.conf
	fi
	slackpkg -batch=on -default_answer=y update
	# Slackpkg treats package arguments as search words, so "gcc" also selects
	# every language frontend. Pass the exact package filenames from its index.
	for slackpkg_name in glibc gcc gcc-g++ binutils; do
		slackpkg_candidate=""
		for slackpkg_series in patches "$slackpkg_main" extra pasture testing; do
			slackpkg_candidate="$(awk -v series="$slackpkg_series" -v name="$slackpkg_name" \
				'$1 == series && $2 == name { print $6; exit }' /var/lib/slackpkg/pkglist)"
			[[ -n "$slackpkg_candidate" ]] && break
		done
		[[ -n "$slackpkg_candidate" ]] || die "Slackware compiler package not found: $slackpkg_name"
		slack_compiler_packages+=("$slackpkg_candidate")
	done
	if [[ "${TIKO_USE_EXTERNAL_X11_SERVER:-0}" == "1" ]]; then
		slack_test_packages=(
			make python3 tar xz procps xterm kernel-headers
			freetype fontconfig harfbuzz graphite2 glib2 icu4c brotli lm_sensors orc
			pixman mesa libdrm libepoxy libglvnd glu xorgproto libxcb libXau libXdmcp
			libXft libXaw libXt libICE libSM libxml2
			libX11 libXext libXpm libXrandr libXrender libXcursor libXi libXmu
			libXinerama libXxf86vm libXfixes libXdamage libXss libXtst
			ncurses gpm libffi alsa-lib pulseaudio
			dbus libasyncns libsndfile flac libvorbis libogg opus mpg123 lame nettle
		)
	else
		slack_test_packages=(
			make python3 tar xz procps xdotool xterm kernel-headers
			xorg-server libXfont2 libfontenc libxshmfence freetype fontconfig
			harfbuzz graphite2 glib2 icu4c brotli lm_sensors orc
			pixman mesa libdrm libepoxy libglvnd glu xorgproto libxcb libXau libXdmcp
			libXft libXaw libXt libICE libSM libxml2
			xkbcomp xkeyboard-config libxkbfile
			libX11 libXext libXpm libXrandr libXrender libXcursor libXi libXmu
			libXinerama libXxf86vm libXfixes libXdamage libXss libXtst
			ncurses gpm libffi alsa-lib pulseaudio
			dbus libasyncns libsndfile flac libvorbis libogg opus mpg123 lame nettle
		)
	fi
	case "$FBC_ARCH" in
		x86_64|aarch64)
			slack_test_packages+=(libxshmfence vulkan-sdk)
			if [[ "$FBC_RELEASE" == "current" ]]; then
				slack_test_packages+=(llvm libpciaccess xcb-util-keysyms wayland libdisplay-info libedit)
			fi
			;;
	esac
	slack_test_packages+=("${slack_compiler_packages[@]}")
	# Fontconfig runs fc-cache during installation. Slackware current can
	# otherwise install fontconfig before the font stack runtime libraries.
	for slackpkg_name in brotli graphite2 freetype harfbuzz glib2; do
		slackpkg -batch=on -default_answer=y install "$slackpkg_name"
	done
	slackpkg -batch=on -default_answer=y install "${slack_test_packages[@]}"
	# Slackware 15.0's Mesa software renderer needs the LLVM 13 compatibility
	# libraries from extra; they are not in the base package series.
	case "$FBC_RELEASE/$FBC_ARCH" in
		15.0/x86_64)
			llvm_compat_url="http://slackware.osuosl.org/slackware64-15.0/extra/llvm13-compat-13.0.0-x86_64-1_slack15.0.txz"
			;;
		15.0/i586)
			llvm_compat_url="http://slackware.osuosl.org/slackware-15.0/extra/llvm13-compat-13.0.0-i586-1_slack15.0.txz"
			;;
		*)
			llvm_compat_url=""
			;;
	esac
	if [[ -n "$llvm_compat_url" ]]; then
		llvm_compat_package="/var/cache/packages/${llvm_compat_url##*/}"
		llvm_compat_name="${llvm_compat_url##*/}"
		llvm_compat_checksums="/tmp/llvm13-compat-CHECKSUMS.md5"
		if [[ ! -s "$llvm_compat_package" ]]; then
			rm -f "$llvm_compat_package"
			wget -O "$llvm_compat_package" "$llvm_compat_url"
		fi
		wget -q -O "$llvm_compat_checksums" "${llvm_compat_url%/*}/CHECKSUMS.md5"
		llvm_compat_checksum="$(awk -v filename="./$llvm_compat_name" '$2 == filename { print }' "$llvm_compat_checksums")"
		[[ -n "$llvm_compat_checksum" ]] || die "Slackware checksum is missing for $llvm_compat_name"
		printf '%s\n' "$llvm_compat_checksum" | \
			(cd /var/cache/packages && md5sum -c -) || \
			die "Slackware checksum verification failed for $llvm_compat_name"
		installpkg "$llvm_compat_package"
	fi
	ldconfig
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
# On an x86_64 Docker host, use host Clang for target C-to-assembly compilation
# when the runner mounted its runtime.  FreeBASIC still runs in this target
# container, and the target assembler and linker still produce the executable.
if [[ "${TIKO_HOST_CLANG_CROSS:-0}" == "1" && "$(uname -m)" != "x86_64" ]]; then
	export GCC=/repo/build_scripts/tiko-patches/host-clang-cross-gcc.sh
	case "$FBC_ARCH" in
		armhf|armv7|armv7h|armv7l)
			export AS=/repo/build_scripts/tiko-patches/armhf-as-v7.sh
			;;
		i586)
			target_assembler="$(gcc -print-prog-name=as)"
			if [[ "$target_assembler" != "as" && -x "$target_assembler" ]]; then
				export AS="$target_assembler"
			fi
			;;
	esac
	echo "Using host Clang for target C compilation; target GCC remains the linker."
fi
if [[ "$FBC_FAMILY/$FBC_DISTRO/$FBC_RELEASE/$FBC_ARCH" == "rpm/rocky/10/riscv64" ]]; then
	export AS=/repo/build_scripts/tiko-patches/riscv64-as-rv64gc.sh
fi
if [[ "${TIKO_HOST_XDOTOOL:-0}" == "1" ]]; then
	mkdir -p /tmp/tiko-host-x11
	ln -sf /repo/build_scripts/tiko-patches/host-x11-tool.sh \
		/tmp/tiko-host-x11/xdotool
	PATH="/tmp/tiko-host-x11:$PATH"
	export PATH
fi
if [[ "${TIKO_USE_EXTERNAL_X11_SERVER:-0}" == "1" && \
	"${TIKO_HOST_XDOTOOL:-0}" != "1" ]]; then
	gcc -std=c11 -O2 -Wall -Wextra -Werror \
		/repo/build_scripts/tiko-patches/tiko-xdotool.c \
		-lXtst -lX11 -o /usr/local/bin/xdotool
fi
cache_binary=""
if [[ -n "${TIKO_BINARY_CACHE_KEY:-}" ]]; then
	cache_binary="/tiko-binary-cache/$TIKO_BINARY_CACHE_KEY"
fi

if [[ -n "$cache_binary" && -s "$cache_binary" && \
	-s "$cache_binary.sha256" ]] && \
	(cd /tiko-binary-cache && \
		sha256sum -c -- "$TIKO_BINARY_CACHE_KEY.sha256" >/dev/null 2>&1); then
	echo "Reusing Tiko binary cache: $TIKO_BINARY_CACHE_KEY"
	mkdir -p /tmp/tiko-source/bin/assets/fonts \
		/tmp/tiko-source/bin/LICENSES
	cp -p "$cache_binary" /tmp/tiko-source/bin/tiko
	cp src/Images/app.png src/Images/app.bmp /tmp/tiko-source/bin/assets/
	cp src/omaGUI-main/assets/fonts/cascadia_mono.ogf \
		src/omaGUI-main/assets/fonts/cascadia_mono_9.ogf \
		src/omaGUI-main/assets/fonts/terminal_spleen_8x16.ogf \
		src/omaGUI-main/assets/fonts/noto_sans_cjk_sc.ogf \
		src/omaGUI-main/assets/fonts/noto_sans_ui.ogf \
		src/omaGUI-main/assets/fonts/noto_sans_ui_bold.ogf \
		/tmp/tiko-source/bin/assets/fonts/
	cp src/omaGUI-main/LICENSES/Cascadia-Mono-OFL.txt \
		src/omaGUI-main/LICENSES/Spleen-BSD-2-Clause.txt \
		src/omaGUI-main/LICENSES/Noto-CJK-OFL.txt \
		src/omaGUI-main/LICENSES/Noto-Sans-OFL.txt \
		/tmp/tiko-source/bin/LICENSES/
else
	if ! ./_compile.sh > /out/tiko-build.log 2>&1; then
		cat /out/tiko-build.log >&2 || true
		die "Tiko compilation failed"
	fi
	if [[ -n "$cache_binary" && "${TIKO_BINARY_CACHE_WRITE:-0}" == "1" ]]; then
		cache_temporary="$cache_binary.tmp.$$"
		checksum_temporary="$cache_binary.sha256.tmp.$$"
		cp -p /tmp/tiko-source/bin/tiko "$cache_temporary"
		cache_checksum="$(sha256sum "$cache_temporary" | awk '{ print $1 }')"
		printf '%s  %s\n' "$cache_checksum" "$TIKO_BINARY_CACHE_KEY" \
			> "$checksum_temporary"
		mv -f "$cache_temporary" "$cache_binary"
		mv -f "$checksum_temporary" "$cache_binary.sha256"
	fi
fi

python3 /repo/build_scripts/tiko-patches/package-native-linux.py \
	--source-root /tmp/tiko-source \
	--output-dir /out \
	--family "$FBC_FAMILY" \
	--distro "$FBC_DISTRO" \
	--release "$FBC_RELEASE" \
	--arch "$FBC_ARCH"

case "$FBC_FAMILY" in
	deb) package_pattern='tiko-editor_*.deb' ;;
	apk) package_pattern='tiko-editor-*.apk' ;;
	rpm) package_pattern='tiko-editor-*.rpm' ;;
	archlinux) package_pattern='tiko-editor-*.pkg.tar.*' ;;
	slackware) package_pattern='tiko-editor-*.txz' ;;
	*) die "unsupported native package format: $FBC_FAMILY" ;;
esac
package_path="$(find /out -maxdepth 1 -type f -name "$package_pattern" -print | sort | head -n 1)"
[[ -n "$package_path" ]] || die "native Tiko package was not created"
cd /out
sha256sum -c "$(basename "$package_path").sha256"
case "$FBC_FAMILY" in
	deb) apt-get install -y "$package_path" ;;
	apk) apk add --no-cache --allow-untrusted "$package_path" ;;
	rpm)
		if command -v zypper >/dev/null 2>&1; then
			zypper --non-interactive install --allow-unsigned-rpm "$package_path"
		else
			dnf install -y "$package_path"
		fi
		;;
	archlinux) pacman -U --noconfirm "$package_path" ;;
	slackware) installpkg "$package_path" ;;
esac

export TIKO_APP=/usr/bin/tiko-editor
if [[ "$FBC_FAMILY" == "apk" ]]; then
	export TIKO_DEFAULT_SETTINGS=/usr/lib/tiko-editor/tiko_native.ini
else
	export TIKO_DEFAULT_SETTINGS=/opt/tiko-editor/tiko_native.ini
fi
export TIKO_TEST_OUTPUT=/out/evidence
export TIKO_TEST_CONFIG_HOME=/tmp/tiko-test-config
export TIKO_TEST_HOME=/tmp/tiko-test-home
export TIKO_TARGET_LABEL
rm -rf "$TIKO_TEST_OUTPUT"
mkdir -p "$TIKO_TEST_OUTPUT"
bash /repo/build_scripts/tiko-patches/test-linux-f5.sh

# end of linux-container-entry.sh
