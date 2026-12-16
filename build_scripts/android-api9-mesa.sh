#!/usr/bin/env bash
# Project: FreeBASIC Android tools
# File: android-api9-mesa.sh
# Purpose: Build the optional ARMv7 desktop OpenGL object for Gingerbread.
# Responsibilities: Verify Mesa, configure softpipe and bundle its static dependencies.
# The caller selects the NDKs. This script does not build or install an APK.
set -euo pipefail

root=$FBANDROID_PREFIX
export CC=$FBANDROID_API9_CC
mkdir -p "$root/out/android-api9/mesa"
cd "$root/out/android-api9/mesa"
B=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin
D=$ANDROID_NDK_R15C/sources/cxx-stl
U=$D/llvm-libc++/libs/armeabi-v7a
M=mesa-20.3.5

if [[ ! -f "$U/libc++_static.a" ]]; then
    echo "The r15c NDK must include sources/cxx-stl and sources/android/support" >&2
    exit 1
fi
if [[ ! -f mesa.tar.xz ]]; then
    curl -fL "https://archive.mesa3d.org/older-versions/20.x/$M.tar.xz" -o mesa.tar.xz.tmp
    mv mesa.tar.xz.tmp mesa.tar.xz
fi
echo "909a72df63dfa3c0844ccf44a26ac028d148297ed333ab51560893923d7691ce  mesa.tar.xz" | sha256sum -c -
# Reuse the patched tree for changes confined to the FreeBASIC driver.
# Interrupted extractions are safe to retry because tar restores each input.
if [[ ! -f "$M/.api9-ready" || "$0" -nt "$M/.api9-ready" ]]; then
    tar -xf mesa.tar.xz

    # API 9 lacks pthread barriers, timed mutexes, open_memstream and
    # getprogname. Use Mesa's fallback implementations and the public NDK log API.
    sed -i 's/#if defined(HAVE_PTHREAD) \&\& !defined(__APPLE__)/& \&\& !defined(__ANDROID__)/' "$M/src/util/u_thread.h"
    sed -i '/^#define EMULATED_THREADS_USE_NATIVE_TIMEDLOCK$/d' "$M/include/c11/threads_posix.h"
    sed -i 's/#elif defined(__APPLE__)/#elif defined(__APPLE__) || defined(__ANDROID__)/' "$M/src/util/memstream.c"
    sed -i '/^#elif defined(ANDROID)/,+1s/getprogname()/"FreeBASIC"/' "$M/src/util/u_process.c"
    sed -i 's@<log/log.h>@<android/log.h>@;s/LOG_PRI(/__android_log_print(/' "$M/src/util/os_misc.c"

    # Bionic on Gingerbread has no ELF TLS. Avoid pulling host expat into
    # a cross build with the XML configuration drivers disabled.
    sed -i "s/^if not \['windows', 'freebsd', 'openbsd'\].*/if false/;s/required: not with_platform_android or with_any_broadcom or with_any_intel/required: false/" "$M/meson.build"
    touch "$M/.api9-ready"
fi

# The clang wrapper searches the Bionic headers before system includes.
# Put the r15c compatibility wrappers first so include_next reaches Bionic.
mkdir -p include
cp -pu "$D"/../android/support/include/{stdlib,locale,wchar,wctype,stdio,math,xlocale}.h include/
I=$ANDROID_NDK_R15C/sysroot/usr/include
mkdir -p pc
cat >pc/zlib.pc <<EOT
Name: zlib
Description: Android NDK zlib
Version: $(awk '/^#define ZLIB_VERSION / {gsub(/"/,"",$3);print $3}' "$I/zlib.h")
Libs: -lz
EOT
cat >arm.ini <<EOT
[binaries]
c = '$CC'
cpp = ['$CC', '--driver-mode=g++','-nostdinc++','-nostdlib++','-isystem','$D/llvm-libc++/include','-isystem','$D/llvm-libc++abi/include','-isystem','$D/../android/support/include']
ar = '$B/llvm-ar'
strip = '$B/llvm-strip'
pkgconfig = 'pkg-config'
[properties]
pkg_config_libdir = '$PWD/pc'
needs_exe_wrapper = true
[host_machine]
system = 'android'
cpu_family = 'arm'
cpu = 'armv7'
endian = 'little'
[built-in options]
c_args = ['-fPIC','-O1','-U_FILE_OFFSET_BITS','-Wno-incompatible-function-pointer-types','-isystem','$D/../android/support/include','-I$PWD/include']
cpp_args = ['-fPIC','-O1','-U_FILE_OFFSET_BITS','-I$PWD/include']
cpp_link_args = ['-L$U','-lc++_static','-lc++abi','-landroid_support','-lunwind','-llog','-lm','-ldl']
EOT

options=()
if [[ -f build/build.ninja ]]; then
    options+=(--reconfigure)
fi
meson setup "${options[@]}" build "$M" --cross-file arm.ini --wrap-mode=nofallback \
    --buildtype=plain -Db_ndebug=true -Dplatforms= -Ddri-drivers= \
    -Dgallium-drivers=swrast -Dvulkan-drivers= -Dglx=disabled -Degl=disabled \
    -Dgbm=disabled -Dosmesa=gallium -Dllvm=disabled -Dshared-glapi=disabled \
    -Dgles1=disabled -Dgles2=disabled -Dlibunwind=disabled -Dshader-cache=disabled \
    -Dbuild-tests=false -Dglx-direct=false
ninja -C build -j"${JOBS:-5}" src/gallium/targets/osmesa/libOSMesa.so
for unit in provider projection; do
    "$CC" -O2 -I "$M/include" -fPIC -c "$root/src/gfxlib2/drivers/android/osmesa/$unit.c" -o "$unit.o"
done

# Match the OSMesa target's archive order. Keep the GL entry points
# available even when the BASIC program loads them only via ScreenGLProc.
mapfile -t libs < <(ninja -C build -t commands src/gallium/targets/osmesa/libOSMesa.so |tail -1 |tr ' ' '\n'|grep -E '^src/.*\.a$')
if [[ ${libs[0]:-} != src/gallium/frontends/osmesa/libosmesa_st.a ||
      ${libs[1]:-} != src/mapi/glapi/libglapi_static.a || ${#libs[@]} -le 2 ]]; then
    echo "Unexpected OSMesa archive order in the Ninja link command" >&2
    exit 1
fi
cd build
"$B/ld.lld" -r -m armelf_linux_eabi -o ../fb-osmesa.tmp ../provider.o ../projection.o src/gallium/targets/osmesa/libOSMesa.so.p/target.c.o \
    --whole-archive "${libs[0]}" "${libs[1]}" --no-whole-archive \
    --start-group "${libs[@]:2}" -L"$U" -lc++_static -lc++abi -landroid_support -lunwind --end-group
"$B/llvm-strip" --strip-debug ../fb-osmesa.tmp
mv ../fb-osmesa.tmp ../fb-osmesa.o

# end of android-api9-mesa.sh
