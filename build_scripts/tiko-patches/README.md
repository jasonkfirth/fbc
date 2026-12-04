# Tiko odd platform patches

These patches target the Tiko Editor 1.3.2 source archive. Apply the eight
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
```

For AmigaOS builds, apply `odd-platform-amiga-display.patch` after these seven
patches. It requests an 800x600 AGA display; gfxlib2 supplies the Intuition
size gadget and resize callback.

The first patch sizes fixed windows from the public display, uses
`FB.GET_WINDOW_METRICS` for the active client area across all four targets,
handles AmigaDOS volume roots in the file picker and build/run paths, provides
OS-specific Places, and sets usable startup sizes for RISC OS and Windows CE.
The volume-startup patch preserves AmigaDOS, AROS, and RISC OS volume paths
when Tiko receives an initial file on its command line.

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
RISC OS keeps one gfx page because Wimp does not provide the page-switching
behavior used by other drivers; the backend selects that single-page mode.
Fullscreen remains available through each driver's native mode handling, but
resizable and fullscreen are mutually exclusive.

F5 follows the build profile's GUI subsystem directly. Console programs open
the OS console host where the image provides one, independent of Tiko's normal
Run via terminal preference. On Windows CE, `cmd.exe` is an
optional ROM component; if it is absent, Tiko reports that console runs need
the component. Graphical programs launch without a console host.

The AmigaDOS launch patch quotes command arguments with native double quotes,
joins volume-root paths without inserting a slash after the colon, and uses
native CLI commands for F5. F5 builds and runs console programs in a `NewShell`
window. F5 starts `NewShell` through `C:Run`, so it works even when the current
CLI has no command search path. The editor reads the build result from its
status file instead of treating the shell launch result as the build result.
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
  --output-dir out/tiko-odd-platform-final/packages/amiga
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
  --base-package out/tiko-odd-platform-final/packages/aros/Tiko.pkg \
  --executable out/tiko-odd-platform-final/aros/bin/tiko \
  --readme out/tiko-odd-platform-final/packages/aros/README.txt \
  --dependency-package out/aros/packages/FreeBASIC-1.20.6-r3-aros-x86_64.pkg \
  --dependency-package out/aros/packages/FreeBASIC-Developer-1.20.6-r1-aros-x86_64.pkg \
  --output-dir out/tiko-odd-platform-final/packages/aros
```

The AROS ZIP includes the editor PKG plus the matching FreeBASIC and Developer
PKGs. Install the FreeBASIC and Developer packages before using F5; the
Developer package supplies the on-device compiler and linker tools.

The RISC OS package helper stages the AIF executable with the runtime assets.
It gives the linker ELF a distinct RISC OS filename so it cannot shadow the
case-insensitive AIF name:

```sh
python3 build_scripts/tiko-patches/package-riscos.py \
  --source-root out/tiko-odd-platform-final/riscos \
  --dependency-package out/riscos/packages-odd-cursor2/FreeBASIC_1.20.6-8.zip \
  --dependency-package out/riscos/packages-odd-cursor2/GCC4_4.7.4-Rel6-8.zip \
  --dependency-package out/riscos/packages-odd-cursor2/SharedUnixLibrary_1.16-8.zip \
  --dependency-package out/riscos/packages-odd-cursor2/DRenderer_0.56-r-8.zip \
  --output-dir out/tiko-odd-platform-final/packages/riscos
```

The RISC OS ZIP keeps these toolchain RiscPkg archives in its `toolchains`
drawer with their RISC OS ZIP file type.

The Windows CE bundle includes the CE editor and its Linux-hosted ARM
cross-SDK. The SDK requires the external CeGCC host tools and cannot run on a
CE device, so local CE compilation remains unsupported. Console F5 also needs
the image's optional `cmd.exe` component.

```sh
python3 build_scripts/tiko-patches/package-wince.py \
  --editor-root out/tiko-odd-platform-final/packages/wince/Tiko \
  --cross-sdk out/wince/packages/compiler/FreeBASIC-1.20.6-r4-wince-arm-cross-linux-x86_64.zip \
  --output-dir out/tiko-odd-platform-final/packages/wince
```

## Linux archive package

Compile Tiko with the FreeBASIC compiler installed in the target container, then
create a target-labelled archive from that local build tree:

```sh
cd /path/to/tiko-editor
./_compile.sh
python3 /path/to/fbc/build_scripts/tiko-patches/package-linux.py \
  --source-root /path/to/tiko-editor \
  --output-dir /path/to/fbc/out/tiko/packages/linux/ubuntu/resolute/amd64 \
  --distro ubuntu --release resolute --arch amd64
```

The `.tar.xz` contains the executable, runtime assets, settings, notices, and
an installer. The installed editor uses the system's FreeBASIC compiler for
F5. The build and F5 smoke run should use the target architecture and an active
graphics display; console profiles require an available terminal emulator.


The matrix runner reads the Linux rows from the FreeBASIC package matrix. It
creates one `--rm` Docker container per target, installs the matching local
FreeBASIC package, builds and installs Tiko, and sends F5 to both test programs
under Xvfb. It records package checksums, test evidence, logs, and resumable
success markers under `out/tiko`:

```sh
python3 build_scripts/tiko-patches/build-linux-matrix.py --list
python3 build_scripts/tiko-patches/build-linux-matrix.py --target deb:debian:trixie:amd64
python3 build_scripts/tiko-patches/build-linux-matrix.py --family deb
```

The Linux runner excludes the BSD and Haiku VM rows; those require the existing
OS-specific VM builders and their native package formats.
