# Package repository and installation

The packages built for this development branch are published at
[deb.fbxl.net](https://deb.fbxl.net/). This is an unofficial, experimental
package repository. The upstream FreeBASIC downloads remain at SourceForge and
the upstream project remains at [freebasic.net](https://freebasic.net/).

## Universal installer

On a supported Unix-like host, download the dispatcher, inspect it if desired,
and run it with the system shell:

```sh
curl -fsSLO https://deb.fbxl.net/install.sh
sh install.sh
```

The dispatcher detects Debian, Ubuntu, Raspbian, Alpine, postmarketOS, Fedora,
AlmaLinux, Rocky Linux, openSUSE, Slackware, the BSD family, Haiku, illumos,
Solaris, macOS, and Cygwin. `FREEBASIC_INSTALL_TARGET` can override detection,
and `FREEBASIC_REPO_URL` can point the installer at a staging mirror.

The distro-specific scripts accept `--release`, `--arch`, and `--base-url` when
an automatic value is unsuitable. They also accept `--skip-repo`,
`--skip-install`, and `--skip-verify` for package maintenance work.

The actively qualified Linux lanes for this release are Ubuntu Resolute,
Debian Trixie and Sid, Raspbian Trixie, current postmarketOS, Rocky Linux 10,
AlmaLinux 10, openSUSE Leap 16.0, and openSUSE Tumbleweed. Other retained files
remain downloadable, but their presence does not imply current qualification.

## Debian-family matrix maintenance

The Debian, Ubuntu, and Raspbian release matrix builds each package in a
target-architecture container. Foreign arm64 and riscv64 containers use two
make workers. Other foreign containers remain serial to limit QEMU pressure.

Lintian does not execute package payloads. For a foreign-architecture row, the
matrix therefore collects the packages in the target container and validates
the resulting `.changes` file in a native-CPU container from the same distro
release. Raspbian uses Debian Trixie's native validator because the Raspbian
image has no x86-64 variant. This keeps the distro's Lintian policy while
avoiding Perl and package analysis under QEMU. Each Lintian invocation has a
30-minute limit controlled by `FBC_PACKAGE_LINTIAN_TIMEOUT_SECONDS`.

The matrix streams Docker output to the Actions log and also retains it in
`out/linux/.../docker_build.log` or `out/raspbian/.../docker_build.log`. UTC
markers identify image pull, package build, and Lintian phases. A manual Actions
run can set `full_linux_matrix` and name one row in `linux_matrix_target`, such
as `debian-sid-arm64`, to troubleshoot that row without rebuilding the other
targets. Use `all` for release qualification.

## Package groups

On Debian and Ubuntu, `freebasic-full` installs the normal compiler plus the
bindings, examples, documentation, and the target packages recommended for
that distribution. Android remains a separately selected package. Smaller
installations can select individual packages:

- `freebasic` contains the host compiler.
- `freebasic-runtime` and `freebasic-dev` contain runtime libraries and public
  development files.
- `freebasic-bindings`, `freebasic-examples`, and `freebasic-doc` contain their
  named data sets.
- `freebasic-js`, `freebasic-android`, `freebasic-wii`, and `freebasic-nuttx`
  add optional target SDKs. Xbox packages are published beside the Resolute
  amd64 packages and under the Windows Xbox directory.

Windows standalone archives and installers are grouped under `mingw32/`,
`mingw32-js/`, `mingw32-android/`, `mingw32-wii/`, and `mingw32-xbox/`. DOS,
BSD, Haiku, illumos, Solaris, macOS, Cygwin, AROS, RISC OS, and Windows CE have
separate top-level directories when a package or cross-target output exists.
The core Windows package provides a combined Win32/Win64 installer and a
separate Windows ARM64 installer. JavaScript, Android, Wii, and Xbox each have
a dedicated Windows installer. Package directories may also contain standalone
archives, depending on the target and release.

Other published target directories include [AmigaOS](https://deb.fbxl.net/AmigaOS/),
[AROS](https://deb.fbxl.net/aros/), [Cygwin](https://deb.fbxl.net/cygwin/),
[DragonFly BSD](https://deb.fbxl.net/Dragonfly/), [FreeBSD](https://deb.fbxl.net/FreeBSD/),
[Haiku](https://deb.fbxl.net/Haiku/), [illumos](https://deb.fbxl.net/illumos/),
[macOS](https://deb.fbxl.net/macos/), [MS-DOS](https://deb.fbxl.net/msdos/),
[NetBSD](https://deb.fbxl.net/NetBSD/), [OpenBSD](https://deb.fbxl.net/OpenBSD/),
[RISC OS](https://deb.fbxl.net/riscos/), [Solaris](https://deb.fbxl.net/Solaris/),
[Windows 95](https://deb.fbxl.net/win95/), and
[Windows CE](https://deb.fbxl.net/wince/). Availability and architecture vary by
folder and release; follow each directory's `SHA256SUMS` file.

The GCC 16.1.0 Win32/Win64 installer and ZIP include `libsfx.a` and `libsfxmt.a`
under both `lib/win32/` and `lib/win64/`, along with the SFX headers and examples.

The current Windows installers are available directly:

- Win32/Win64 with PCRE 8.45 and TRE 0.9.0, built with GCC 16.1.0. [Installer](https://deb.fbxl.net/mingw32/FreeBASIC-1.20.6-winlibs-gcc-16.1.0-setup.exe) · [ZIP](https://deb.fbxl.net/mingw32/FreeBASIC-1.20.6-winlibs-gcc-16.1.0.zip)
- [Windows ARM64 Clang 22.1.8](https://deb.fbxl.net/mingw32/FreeBASIC-1.20.6-winlibs-arm64-clang-22.1.8-setup.exe)
- [JavaScript target](https://deb.fbxl.net/mingw32-js/FreeBASIC-1.20.6-fbc-js-setup.exe)
- [Android target](https://deb.fbxl.net/mingw32-android/FreeBASIC-1.20.6-fbc-android-setup.exe)
- [Wii target](https://deb.fbxl.net/mingw32-wii/FreeBASIC-1.20.6-fbc-wii-setup.exe)
- [Xbox target](https://deb.fbxl.net/mingw32-xbox/FreeBASIC-1.20.6-fbc-xbox-setup.exe)

Always use the repository directory listing or `repo.json` to discover the
current file. Some target families deliberately retain earlier packages, and
not every host-side package is rebuilt in every release.

## Tiko Editor downloads

Tiko Editor 1.3.2 application packages are published separately from the
compiler packages at the [Tiko download index](https://deb.fbxl.net/tiko/).
The index currently lists Linux builds for Debian Sid, Debian Trixie, and
Ubuntu Resolute, plus AmigaOS m68k, Android, AROS x86_64, macOS arm64 and
x86_64, RISC OS ARM, Windows 95 x86, and Windows CE ARM builds. It links to a
target-specific `SHA256SUMS` file for each package directory; use the index to
select the exact distribution and architecture.

## Android development on an Android phone

The Termux bootstrap uses a native ARM64 Ubuntu PRoot for the FreeBASIC host
compiler and Termux's native Clang, NDK sysroot, AAPT2, D8, Java, and APK signer.
It does not install QEMU or x86-64 NDK host binaries.

In Termux:

```sh
pkg install curl
curl -fLO https://deb.fbxl.net/install/termux-ubuntu-android-bootstrap.sh
chmod 700 termux-ubuntu-android-bootstrap.sh
./termux-ubuntu-android-bootstrap.sh
```

The normal run provisions the PRoot and builds an `arm64-v8a` smoke-test APK.
Use `--setup-only` to provision without building the smoke test. The script
verifies the SHA-256 of every downloaded compiler, target package, and Android
platform jar before extracting it.

## Integrity and release identity

Each package directory contains a `SHA256SUMS` file. Complete repository
releases also publish a versioned `release-<version>-SHA256SUMS` manifest at
the root. The root `repo.json` records the repository release, source commit,
package families, tested platforms, and generation time.

For a downloaded file:

```sh
sha256sum -c SHA256SUMS
```

Run the check from the directory containing both the download and its matching
`SHA256SUMS` entry. Do not mix a checksum file from one package directory with
a similarly named package from another distribution or architecture.

## Windows 95 standalone package

The Windows 95 package is a separate 32-bit package because its native
compiler tools and runtime compatibility requirements differ from the current
Win32 package. Build and qualify the package tree first, then create its ZIP
archive and checksum manifest with:

```sh
./build_scripts/win95-package-freebasic.sh \
  --package-root out/win95/FreeBASIC-VERSION-win95
```

The package tree name supplies the release version. The packaging step checks
for the compiler, Win95-compatible assembler and linker, tool CRT, and core
runtime libraries before writing
`out/win95/packages/win95_freebasic-VERSION.zip`.

<!-- end of packages.md -->
