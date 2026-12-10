# Tiko odd platform patches

These patches target the Tiko Editor 1.3.2 source archive. Apply the twelve
patches from the extracted `Tiko-Editor-1.3.2` directory, in this order:

```sh
patch --binary -p1 < /path/to/odd-platform-window-places.patch
patch --binary -p1 < /path/to/odd-platform-volume-startup.patch
patch --binary -p1 < /path/to/odd-platform-gfxlib-resize.patch
patch --binary -p1 < /path/to/odd-platform-gfx2-build.patch
patch --binary -p1 < /path/to/odd-platform-amigados-launch.patch
patch --binary -p1 < /path/to/odd-platform-native-launch.patch
patch --binary -p1 < /path/to/odd-platform-amiga-f5-launch.patch
patch --binary -p1 < /path/to/odd-platform-wince-compat.patch
patch --binary -p1 < /path/to/odd-platform-wince-mips.patch
patch --binary -p1 < /path/to/odd-platform-wince-host-bridge.patch
patch --binary -p1 < /path/to/odd-platform-wince-console-launch.patch
patch --binary -p1 < /path/to/odd-platform-riscos-f5.patch
```

For AmigaOS builds, apply `odd-platform-amiga-display.patch` after the patches
above. It requests an 800x600 AGA display; gfxlib2 supplies the Intuition
size gadget and resize callback.

The first patch sizes fixed windows from the public display, uses
`FB.GET_WINDOW_METRICS` for the active client area across all four targets,
handles AmigaDOS volume roots in the file picker and build/run paths, provides
OS-specific Places, and sets usable startup sizes for RISC OS and Windows CE.
The volume-startup patch preserves AmigaDOS, AROS, and RISC OS volume paths
when Tiko receives an initial file on its command line.

## Tiko package architecture matrix

The odd-platform Tiko packages in `out/packages` cover each FreeBASIC target
architecture supported by these operating systems:

| Platform | CPU architectures | Package archives |
| --- | --- | --- |
| AmigaOS | m68k | `Tiko-Editor-1.3.2-amigaos-m68k.zip` |
| AROS | x86_64, ARM, m68k | `Tiko-Editor-1.3.2-aros-x86_64.zip`, `Tiko-Editor-1.3.2-aros-arm.zip`, `Tiko-Editor-1.3.2-aros-m68k.zip` |
| RISC OS | ARM | `Tiko-Editor-1.3.2-riscos-arm.zip` |
| Windows CE | ARM, MIPS | `Tiko-Editor-1.3.2-wince-arm.zip`, `Tiko-Editor-1.3.2-wince-mips.zip` |

AROS and Windows CE each have one checksum manifest beside their package ZIPs.
The package helpers also write per-archive manifests for AmigaOS and Windows CE.

## Graphics support on the odd-platform targets

Tiko's shared omaGUI backend uses the gfxlib2 software renderer on AmigaOS,
AROS, RISC OS, and Windows CE. Its common path relies on `ScreenRes`, screen
and window metrics, `ScreenLock`, pixel/line/fill drawing, image operations,
text rendering, and gfxlib keyboard and mouse events. Those operations stay on
the ordinary gfxlib2 path for these targets. OMAGUI's OpenGL fast path is
selected only for Windows with gfxlib3; the four gfxlib2 drivers intentionally
reject OpenGL and shaped-window flags.

The patched `_compile.sh` reads the selected compiler target and omits `-gfx3`
for these four ports, which use their packaged gfxlib2 archive. Set `FBC` to a
target compiler wrapper when cross-compiling.

The native mouse pointer can be hidden while omaGUI draws an alternate cursor.
AmigaOS and AROS use each Intuition window's pointer image. RISC OS hides the
Wimp pointer only while it is over the graphics window and restores the system
pointer when the Wimp reports another window under it. Windows CE uses
ShowCursor.
RISC OS also requests WindowScroll extended scroll events and converts wheel
notches to gfxlib2 wheel input when that module is available.

Windows CE uses COREDLL for system imports and does not provide the desktop
User32 timing and activation calls. The CE compatibility patch uses the
portable directory and clipboard fallbacks and excludes OMAGUI's optional
desktop-only helper module. The gfxlib2 driver continues to own the native
window and metrics. FreeBASIC's CE target always links with its WinMain startup
and does not accept `-s` subsystem switches; Tiko strips them when compiling
on CE but keeps the selected profile for F5 routing. CE console F5 therefore
depends on the image's optional Console Window component.

Windowed resize is part of the shared path. Each driver exposes the native
client area through `FB.GET_WINDOW_METRICS`, accepts native resize events, and
reallocates its presentation surface before gfxlib2 adopts the new dimensions.
The gfxlib backend passes OMAGUI's resizable flag through on AmigaOS, AROS,
RISC OS, and Windows CE, so Tiko's resizable startup mode reaches those driver
callbacks.
The RISC OS driver keeps the Wimp title in an indirect text buffer, allowing
OMAGUI's `WindowTitle` updates to change Tiko's title as the active document
changes.
Resizable RISC OS windows also expose Wimp's Toggle Size button to maximize
the window and restore its previous size.
RISC OS keeps one gfx page because Wimp does not provide the page-switching
behavior used by other drivers; the backend selects that single-page mode.
Fullscreen remains available through each driver's native mode handling, but
resizable and fullscreen are mutually exclusive.

F5 follows the build profile's GUI subsystem directly. Console programs open
the OS console host where the image provides one, independent of Tiko's normal
Run via terminal preference. On Windows CE, `cmd.exe` is an
optional ROM component; if it is absent, Tiko reports that console runs need
the component. Graphical programs launch without a console host.

The MIPS CE Tiko build uses omaGUI's RTLib `GetAttr` path for structural root
checks. The CE target has no desktop C runtime `_access` import library.
The Pocket Console command processor starts at the storage root even when
`ShellExecuteEx` supplies a working directory, and its `cd` command cannot
resolve the quoted Storage Card path with spaces. The CE F5 batch therefore
uses absolute paths for the batch, executable, and cleanup files.

The AmigaDOS launch patch quotes command arguments with native double quotes,
joins volume-root paths without inserting a slash after the colon, and uses
native CLI commands for F5. F5 builds and runs console programs in a `NewShell`
window. F5 uses `Run` to detach `NewShell` while the editor checks the build
status file. The current CLI search path must include `C:`, as it does after
the standard AmigaOS startup sequence.
Build-only actions run in a separate CLI and return the compiler status through
a small file, keeping the editor responsive. Project builds use
`C:Execute` command files so they can change into the project directory first.
The compiler changes into the source or project directory and receives relative
source and output names, matching the AmigaDOS command-line format.
AROS builds select the `aros` compiler target unless the profile already chooses
one. This keeps paths with spaces intact, preserves session and temporary files
on volume roots, avoids POSIX command separators, and uses native compiler log
redirection (`>` on AROS and classic AmigaOS 3.1). The AmigaOS 3.1 Shell passes
`*>` through as an argument, so FBC output uses `>` on both systems. AROS uses
`T:` for temporary scripts when no temporary directory is configured and gives
the compiler and F5 console a 1 MiB CLI stack, matching the AROS package smoke
setup. The matching FreeBASIC runtime changes are in `src/gfxlib2`.

The Amiga F5 patch checks the selected `-s gui` option on AmigaOS and AROS. F5
builds console programs in `NewShell`; GUI programs run through a detached CLI
with input and output redirected to `NIL:`. AmigaOS gives GCC-Pack's FBC/GCC
build process an 8 MiB CLI stack; AROS retains the 1 MiB stack used by its
package smoke tests.

The native-launch patch opens a RISC OS TaskWindow for console builds and a
Windows CE command window when the image has `\Windows\cmd.exe`. It passes the
selected build profile's GUI subsystem setting through F5, so graphical builds
start directly without a console. A Windows CE image without the optional
Console Window component reports that console runs need that component.

For cross builds, set `FBC` to the target wrapper. The compile script asks it
for `-print target` and selects gfxlib2 for AmigaOS, AROS, RISC OS, and Windows
CE; other targets retain the gfxlib3 default.

The AmigaOS editor ZIP can bundle its native compiler and GCC-Pack installer
with the package helper:

```sh
python3 build_scripts/tiko-patches/package-amiga.py \
  --editor-root out/tiko-odd-platform-final/packages/amiga/Tiko \
  --native-config /path/to/Tiko-Editor-1.3.2/tiko_native.ini \
  --freebasic-package out/tiko-odd-platform-final/packages/amiga/compiler-package/FreeBASIC-1.20.6-1-AmigaOS-m68k.zip \
  --output-dir out/packages/amiga
```

The editor ZIP includes FreeBASIC 1.20.6-1, the AmigaOS runtime, headers, and
GCC-Pack 1.0. GCC-Pack still needs the NDK 3.2R4 installer input and the
installed Workbench math libraries in `LIBS:`. GCC-Pack installs its 68020
ixemul runtime during setup. The bundled FreeBASIC compiler links user
programs against that runtime.

When preparing the compiler ZIP, point `AMIGA_FBC_PREFIX` at the GCC-Pack
package staging tree. Keep its a.out startup, core runtime and support
archives. Use the current Amiga gfxlib archives from the cross build. On the
guest, compile the software floating point comparisons with GCC-Pack and add
them to the staged `libfbsoftfloat.a` alongside the existing helpers:

```text
GG:bin/gcc -O2 -m68020 -msoft-float -c softfloat-unordered.c -o unordered.o
GG:bin/ar rcs libfbsoftfloat.a unordered.o
```

The source is in `build_scripts/amiga/softfloat-unordered.c`. The host
`build_scripts/amiga-package-freebasic.sh` builds the LHA and ZIP from the
resulting tree and the rebuilt native compiler.

The AROS PKG updater replaces the editor executable while preserving the
package's other files, validates the PKG records, and writes the downloadable
ZIP:

```sh
python3 build_scripts/tiko-patches/package-aros.py \
  --arch x86_64 \
  --base-package out/packages/aros/Tiko.pkg \
  --executable out/tiko-odd-platform-final/aros/bin/tiko \
  --readme out/packages/aros/README.txt \
  --dependency-package out/aros/packages/FreeBASIC-1.20.6-r3-aros-x86_64.pkg \
  --dependency-package out/aros/packages/FreeBASIC-Developer-1.20.6-r1-aros-x86_64.pkg \
  --output-dir out/packages/aros
```

Use `--arch x86_64`, `--arch arm`, or `--arch m68k` with the matching
executable and FreeBASIC/Developer dependency packages. AROS supports all three
architectures in this package set. Install FreeBASIC and Developer before using
F5; the Developer package supplies the on-device compiler and linker tools.

The RISC OS package helper stages the AIF executable, the runtime assets and
the Filer's `!Run` launcher. Extract the ZIP into a drawer named `!Tiko` with
an extractor that preserves RISC OS file types. Install the toolchain packages
and launch `!Tiko` from the Filer. The launcher gives Tiko and the installed
compiler the same UnixLib suffix mapping so they agree on where saved source
files live.
It gives the linker ELF a distinct RISC OS filename so it cannot shadow the
case-insensitive AIF name:

```sh
python3 build_scripts/tiko-patches/package-riscos.py \
  --source-root out/tiko-odd-platform-final/riscos \
  --dependency-package out/riscos/packages-odd-wheel/FreeBASIC_1.20.6-9.zip \
  --dependency-package out/riscos/packages-odd-wheel/GCC4_4.7.4-Rel6-9.zip \
  --dependency-package out/riscos/packages-odd-wheel/SharedUnixLibrary_1.16-9.zip \
  --dependency-package out/riscos/packages-odd-wheel/DRenderer_0.56-r-9.zip \
  --output-dir out/packages/riscos
```

The RISC OS ZIP keeps these toolchain RiscPkg archives in its `toolchains`
drawer with their RISC OS ZIP file type.
Tiko builds through a background TaskWindow and reads the compiler log and
return code from files. Console profiles then show a TaskWindow for the
program. GUI profiles start the program directly through the Wimp.

The Windows CE packages include the CE editor and FBC bridge client for ARM and
MIPS. ARM bundles the Linux-hosted ARM cross-SDK and pinned CeGCC host tools;
MIPS bundles the Linux-hosted MIPS SDK and requires host Clang. The host bridge
service compiles F5 requests through the shared Storage Card, so the source and
project must be saved there and the service must be running on the Linux host.
The editor launches GUI programs directly. Console F5 needs the image's
optional Console Window component.

```sh
python3 build_scripts/tiko-patches/package-wince.py \
  --arch arm \
  --editor-root out/tiko-odd-platform-final/packages/wince/Tiko \
  --cross-sdk out/wince/tiko-refresh-20261206/packages/compiler/FreeBASIC-1.20.6-r5-wince-arm-cross-linux-x86_64.zip \
  --bridge-client out/wince/tiko-fbc-bridge.exe \
  --host-bridge build_scripts/wince/tiko-fbc-host-bridge.py \
  --cegcc-archive out/wince/packages/compiler/CeGCC-9.3.0-host-linux-x86_64.tar.xz \
  --output-dir out/packages/wince

python3 build_scripts/tiko-patches/package-wince.py \
  --arch mips \
  --editor-root out/wince/tiko-mips-build-20261209/editor-root \
  --cross-sdk out/wince/packages/compiler/FreeBASIC-1.20.6-r6-wince-mips-cross-linux-x86_64.zip \
  --bridge-client out/wince/tiko-mips-build-20261209/bin/tiko-fbc-bridge.exe \
  --host-bridge build_scripts/wince/tiko-fbc-host-bridge.py \
  --output-dir out/packages/wince
```

## Native Linux packages

The Linux matrix installs the matching local FreeBASIC package, creates the
distribution's native Tiko package, installs it with that package manager, and
checks console and graphical F5 behavior:

| FreeBASIC package family | Tiko package format |
| --- | --- |
| Debian, Ubuntu, Raspbian | `.deb` |
| Alpine, postmarketOS | `.apk` |
| Fedora, Rocky, AlmaLinux, openSUSE | `.rpm` |
| Arch Linux | `.pkg.tar.*` package archive |
| Slackware | `.txz` package with `install/slack-desc` |

Packages are staged under `out/packages/linux/<distro>/<release>/<arch>` and
`out/packages/linux/SHA256SUMS` records the matrix packages. Each package
depends on FreeBASIC 1.20.6 or newer for compiler integration and adds a
`tiko-editor` command. Most families install the editor under
`/opt/tiko-editor`; Alpine and postmarketOS use `/usr/lib/tiko-editor` because
their package policy rejects files under `/opt`.
The build and Tiko F5 checks use the target architecture and a virtual X11
display; console profiles require a terminal emulator.

Tiko selects gfxlib3 on x86_64 and ARM64. Other target architectures, including
ARMv7 and armel, use gfxlib2. Gfxlib3 also requires a supported OS backend.

The matrix runner reads its Linux rows from the FreeBASIC package matrix and
pulls the image for each row's target architecture before creating a disposable
Docker container. If a FreeBASIC build image exists only in the local Docker
cache, the runner reuses it only after confirming its architecture metadata
matches the target. This matters when one image tag is used for both 32-bit and
64-bit Slackware rows. It compiles Tiko once per
architecture and compatible libc baseline, then reuses that binary while it
creates and installs each distro's native package. Every row still installs
its local FreeBASIC package and runs both F5 checks under Xvfb. The source
digest keys the binary cache under `out/tiko/cache/linux-binaries`; native
packages and their aggregate checksum manifest go under `out/packages/linux`.
Logs and resumable success markers stay under `out/tiko`:

```sh
python3 build_scripts/tiko-patches/build-linux-matrix.py --list
python3 build_scripts/tiko-patches/build-linux-matrix.py --target deb:debian:trixie:amd64
python3 build_scripts/tiko-patches/build-linux-matrix.py --family deb
```

The Linux runner excludes the BSD and Haiku VM rows; those require the existing
OS-specific VM builders and their native package formats.

## Other Unix package formats

The BSD VM builders create and install the operating system's package-manager
format. FreeBSD and DragonFly use pkg packages (`.pkg`). OpenBSD and NetBSD
package tools use `.tgz` filenames, but these archives contain the package
metadata their `pkg_add` commands require; they are not portable file bundles.
Haiku uses native `.hpkg` packages installed with `pkgman`.

| Platform | Native Tiko format | Output directory |
| --- | --- | --- |
| FreeBSD | pkg `.pkg` | `out/packages/freebsd/<release>/x86_64` |
| DragonFly BSD | pkg `.pkg` | `out/packages/dragonfly/<release>/x86_64` |
| OpenBSD | package `.tgz` | `out/packages/openbsd/<release>/x86_64` |
| NetBSD | pkgsrc `.tgz` | `out/packages/netbsd/<release>/x86_64` |
| Haiku | `.hpkg` | `out/packages/haiku/<arch>` |

macOS currently distributes Tiko as a signed application bundle in a Finder
drag-install `.dmg`, built by `tools/macos/package.sh` on macOS. A DMG is an
application distribution image, not a macOS Installer `.pkg`. Existing
workspace images are from December 1 and were not rebuilt or requalified from
the current Tiko source because the Linux workspace does not have the macOS
packaging host tools.

No Solaris or illumos FreeBASIC package is present in this workspace, so no
native Tiko package is emitted for those systems.

Debian's sid Loong64 package row uses the Loong64 project's Debian Forky image
because the official `debian:sid` image has no Loong64 manifest. The Forky
image provides the glibc version required by that row's FreeBASIC package.

On an x86_64 host with LLVM 21, the runner mounts the native Clang runtime into
non-x86_64 containers and uses Clang to translate generated C into target
assembly. FreeBASIC, the target assembler, and the target linker still run in
the disposable target container. Without that runtime, the row uses the target
container's GCC for the full build. ARMHF rows set the ARMv7-A hard-float
assembler profile explicitly.

## Android self-host APK

The universal Android APK is staged at
`out/packages/android/Tiko-Android-universal.apk`. It contains NativeActivity
libraries and an on-device FreeBASIC, Clang, and LLD toolchain for ARMv7,
ARM64, and x86_64. Each ABI has its own FreeBASIC runtime, Android sysroot,
Clang resources, compiler, linker, and shared library dependencies.

The base app and FreeBASIC runtime were built with the FreeBASIC Android
1.20.6 package. The embedded self-host compiler is built from the current
checkout, which reports 1.20.7-1. The Android package build uses all three
runtime targets by default. `fbc-android --universal` makes that ABI selection
explicit, and the Linux package test checks the three NativeActivity libraries
in the resulting APK.

`stage-android-selfhost-product.py` copies the shared Tiko assets, stages the
three ABI toolchains, and builds the per-ABI Clang and LLD launchers.
`package-android-selfhost.py` checks the architecture of each compiler and
library, adds the toolchain libraries to the universal base APK, aligns it,
and signs it. The package helper requires `ANDROID_KEYSTORE_PASSWORD` and
`ANDROID_KEY_PASSWORD` in the environment. The workspace APK uses a local
debug key for sideload testing.

The Android self-host package includes the NDK r28 sysroot headers and link
stubs, but not the NDK host tools. Each ABI retains the sysroot's `NOTICE` file,
and package validation requires it. The current Android SDK terms say that
open-source SDK components are governed by their own licenses; no Google SDK
agreement prompt is shown for this bundle. Recheck this if adding NDK or SDK
components that are not covered by their own open-source licenses.

On Android, Compile > Build Android APK... builds a universal APK for the
active saved `.bas` file. It writes the file under
`Android/data/org.freebasic.tikoandroid/files/Tiko/ExportedApks/`. The APK is
signed with a key generated in AndroidKeyStore on that device. Export currently
requires a single source file and uses the package ID `org.freebasic.tikoprogram`,
so installing another export updates that app. `build-android-program-template.sh`
creates the base NativeActivity APK; the on-device script links the current
source for all three ABIs before the Java exporter replaces the template
libraries and signs the APK.

The Windows FreeBASIC Android build script is
`build_scripts/msys2-build-freebasic-android.sh`. Its default ABI matrix builds
the ARMv7, ARM64, and x86_64 FreeBASIC runtimes, and packaged validation builds
a universal smoke APK and checks all three NativeActivity libraries.

The earlier ARM64 package compiled and ran a FreeBASIC `PRINT` program on the
connected Android 12 ARM64 device through Tiko's Console profile. It showed the
program output and exit status. The same source ran from the GUI profile
without opening the console. The APK export action was exercised from Tiko
with a saved graphics smoke program. It compiled libraries for ARMv7, ARM64,
and x86_64, signed the APK with AndroidKeyStore, and saved it under the export
directory above. The exported APK passed signature and alignment checks,
installed on the device, and displayed the program's 320-by-200 yellow border
and text. The device executed its ARM64 library. Interactive programs that
wait for `INPUT` are not yet qualified.
