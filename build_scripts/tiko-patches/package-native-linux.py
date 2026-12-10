#!/usr/bin/env python3
"""
Project: Tiko Editor native Linux package tools
-----------------------------------------------

File: package-native-linux.py

Purpose:

    Build a Tiko package in the native package format for one Linux target.

Responsibilities:

    - stage the editor and its runtime assets under /opt/tiko-editor
    - create DEB, APK, RPM, Arch, or Slackware package metadata
    - invoke the distro's package builder and write a SHA-256 sidecar

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - package-manager installation or Tiko F5 test automation
    - BSD, Haiku, macOS, or Solaris package construction
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import textwrap


FAMILIES = ("deb", "apk", "rpm", "archlinux", "slackware")
REQUIRED_INPUTS = (
    "bin/tiko",
    "bin/assets",
    "bin/LICENSES",
    "settings",
    "tiko_native.ini",
    "changes.txt",
    "LICENSE",
    "README.md",
)
APK_ARCHES = {
    "x86_64": "x86_64",
    "aarch64": "aarch64",
    "armv7": "armv7",
    "ppc64le": "ppc64le",
    "s390x": "s390x",
    "riscv64": "riscv64",
}
FREEBASIC_MINIMUM_VERSION = "1.20.6"


def run(
    command: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
) -> str:
    result = subprocess.run(
        command,
        cwd=cwd,
        env=env,
        check=False,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if result.returncode != 0:
        output = result.stdout.strip()
        details = f"\n{output}" if output else ""
        raise RuntimeError(
            f"command failed with status {result.returncode}: {command!r}{details}"
        )
    return result.stdout


def read_version(source_root: Path) -> str:
    source_text = (source_root / "src" / "tiko.bas").read_text(encoding="utf-8")
    match = re.search(
        r'^Const TIKO_NATIVE_VERSION As String = "([0-9.]+)"',
        source_text,
        re.MULTILINE,
    )
    if match is None:
        raise ValueError("could not read Tiko's native version")
    return match.group(1)


def validate_target_component(value: str, label: str) -> None:
    if re.fullmatch(r"[A-Za-z0-9._+-]+", value) is None:
        raise ValueError(f"invalid {label}: {value}")


def stage_tree(
    source_root: Path,
    package_root: Path,
    version: str,
    distro: str,
    release: str,
    arch: str,
) -> None:
    app_prefix = (
        Path("usr/lib/tiko-editor")
        if distro in ("alpine", "postmarketos")
        else Path("opt/tiko-editor")
    )
    app_root = package_root / app_prefix
    app_root.mkdir(parents=True, exist_ok=True)

    for relative_name in REQUIRED_INPUTS:
        source = source_root / relative_name
        if not source.exists():
            raise ValueError(f"required Tiko package input is missing: {source}")
        destination = app_root / relative_name
        destination.parent.mkdir(parents=True, exist_ok=True)
        if source.is_dir():
            shutil.copytree(
                source,
                destination,
                symlinks=True,
                ignore=shutil.ignore_patterns("*.exe"),
            )
        else:
            shutil.copy2(source, destination)

    executable = app_root / "bin" / "tiko"
    if not executable.is_file():
        raise ValueError(f"built Tiko executable is missing: {executable}")
    executable.chmod(executable.stat().st_mode | 0o111)

    command_link = package_root / "usr" / "bin" / "tiko-editor"
    command_link.parent.mkdir(parents=True, exist_ok=True)
    if distro in ("alpine", "postmarketos", "archlinux"):
        if distro in ("alpine", "postmarketos"):
            # Alpine policy rejects packages that install files under /opt.
            launcher_target = "/usr/lib/tiko-editor/bin/tiko"
        else:
            # Pacman omitted Tiko's command symlink in local ARM and RISC-V tests.
            # A small launcher file is installed reliably across Arch architectures.
            launcher_target = "/opt/tiko-editor/bin/tiko"
        command_link.write_text(
            f"#!/bin/sh\nexec {launcher_target} \"$@\"\n",
            encoding="utf-8",
        )
        command_link.chmod(0o755)
    else:
        command_link.symlink_to("../../opt/tiko-editor/bin/tiko")

    package_notes = (
        package_root / "usr" / "share" / "doc" / "tiko-editor" / "PACKAGE.txt"
    )
    package_notes.parent.mkdir(parents=True, exist_ok=True)
    package_notes.write_text(
        f"Tiko Editor {version}\n"
        f"Target: {distro} {release} {arch}\n"
        f"FreeBASIC {FREEBASIC_MINIMUM_VERSION} or newer is required for F5.\n",
        encoding="utf-8",
    )


def package_deb(
    package_root: Path, output_dir: Path, version: str, arch: str
) -> Path:
    if not shutil.which("dpkg-shlibdeps"):
        environment = os.environ.copy()
        environment["DEBIAN_FRONTEND"] = "noninteractive"
        run(["apt-get", "update", "-qq"], env=environment)
        run(
            ["apt-get", "install", "-y", "--no-install-recommends", "dpkg-dev"],
            env=environment,
        )
    control_dir = package_root / "DEBIAN"
    control_dir.mkdir(parents=True, exist_ok=True)
    executable = package_root / "opt" / "tiko-editor" / "bin" / "tiko"
    dependency_build_dir = package_root.parent / "debian-build"
    source_control = dependency_build_dir / "debian" / "control"
    source_control.parent.mkdir(parents=True, exist_ok=True)
    source_control.write_text(
        "\n".join(
            (
                "Source: tiko-editor",
                "Section: editors",
                "Priority: optional",
                "Maintainer: Tiko Editor maintainers",
                "",
                "Package: tiko-editor",
                f"Architecture: {arch}",
                f"Depends: freebasic (>= {FREEBASIC_MINIMUM_VERSION})",
                "Description: FreeBASIC native code editor",
                " Tiko Editor provides source editing, project management, and F5",
                " compile/run support using the installed FreeBASIC compiler.",
                "",
            )
        ),
        encoding="utf-8",
    )
    shlib_output = run(
        [
            "dpkg-shlibdeps",
            "-O",
            "--package=tiko-editor",
            "-e",
            str(executable),
        ],
        cwd=dependency_build_dir,
    )
    shlib_dependencies = next(
        (
            line.split("=", 1)[1]
            for line in shlib_output.splitlines()
            if line.startswith("shlibs:Depends=")
        ),
        "",
    )
    dependencies = [f"freebasic (>= {FREEBASIC_MINIMUM_VERSION})"]
    if shlib_dependencies:
        dependencies.append(shlib_dependencies)
    control_text = "\n".join(
        (
            "Package: tiko-editor",
            f"Version: {version}-1",
            f"Architecture: {arch}",
            "Section: editors",
            "Priority: optional",
            "Maintainer: Tiko Editor maintainers",
            "Depends: " + ", ".join(dependencies),
            "Description: FreeBASIC native code editor",
            " Tiko Editor provides source editing, project management, and F5",
            " compile/run support using the installed FreeBASIC compiler.",
            "",
        )
    )
    (control_dir / "control").write_text(control_text, encoding="utf-8")

    package_path = output_dir / f"tiko-editor_{version}-1_{arch}.deb"
    run(
        [
            "dpkg-deb",
            "--build",
            "--root-owner-group",
            str(package_root),
            str(package_path),
        ]
    )
    return package_path


def ensure_apk_builder() -> None:
    if shutil.which("abuild") and shutil.which("abuild-keygen"):
        return
    run(["apk", "add", "--no-cache", "abuild", "alpine-sdk"])


def ensure_apk_key() -> None:
    abuild_home = Path.home() / ".abuild"
    if abuild_home.exists() and list(abuild_home.glob("*.rsa")):
        return
    environment = os.environ.copy()
    environment["PACKAGER"] = "Tiko Editor packages <packagers@example.invalid>"
    run(["abuild-keygen", "-a", "-n"], env=environment)


def package_apk(
    package_root: Path,
    output_dir: Path,
    version: str,
    arch: str,
) -> Path:
    apk_arch = APK_ARCHES.get(arch)
    if apk_arch is None:
        raise ValueError(f"unsupported Alpine package architecture: {arch}")
    ensure_apk_builder()
    ensure_apk_key()

    work_root = Path(tempfile.mkdtemp(prefix="tiko-apk-build-"))
    apk_repo = work_root / "repo"
    apk_repo.mkdir()
    source_root = work_root / f"tiko-editor-{version}"
    shutil.copytree(package_root, source_root, symlinks=True)
    source_archive = work_root / f"tiko-editor-{version}.tar.xz"
    with tarfile.open(source_archive, "w:xz", preset=1) as archive:
        archive.add(source_root, arcname=source_root.name, recursive=True)
    source_hash = hashlib.sha512(source_archive.read_bytes()).hexdigest()

    apkbuild = work_root / "APKBUILD"
    apkbuild.write_text(
        textwrap.dedent(
            f'''\
            # Maintainer: Tiko Editor maintainers
            pkgname=tiko-editor
            pkgver={version}
            pkgrel=1
            pkgdesc="FreeBASIC native code editor"
            url="https://github.com/PaulSquires/tiko"
            arch="{apk_arch}"
            license="GPL-3.0-or-later"
            depends="freebasic>={FREEBASIC_MINIMUM_VERSION}"
            options="!check"
            source="$pkgname-$pkgver.tar.xz"
            builddir="$srcdir/tiko-editor-$pkgver"
            sha512sums="{source_hash}  $pkgname-$pkgver.tar.xz"

            build() {{
                :
            }}

            package() {{
                mkdir -p "$pkgdir/usr/lib/tiko-editor" "$pkgdir/usr/bin" \\
                    "$pkgdir/usr/share/doc/tiko-editor"
                cp -a "$builddir/usr/lib/tiko-editor/." "$pkgdir/usr/lib/tiko-editor/"
                cp -a "$builddir/usr/bin/tiko-editor" "$pkgdir/usr/bin/"
                cp -a "$builddir/usr/share/doc/tiko-editor/." \\
                    "$pkgdir/usr/share/doc/tiko-editor/"
            }}
            '''
        ),
        encoding="utf-8",
    )

    environment = os.environ.copy()
    environment["PACKAGER"] = "Tiko Editor packages <packagers@example.invalid>"
    run(
        [
            "abuild",
            "-F",
            "-P",
            str(apk_repo),
            "clean",
            "fetch",
            "unpack",
            "prepare",
            "build",
            "rootpkg",
        ],
        cwd=work_root,
        env=environment,
    )
    packages = sorted(apk_repo.rglob(f"tiko-editor-{version}-r1.apk"))
    if not packages:
        raise ValueError("abuild did not produce a Tiko APK")
    package_path = output_dir / packages[0].name
    if packages[0] != package_path:
        shutil.copy2(packages[0], package_path)
    public_keys = sorted((Path.home() / ".abuild").glob("*.rsa.pub"))
    if public_keys:
        shutil.copy2(public_keys[0], output_dir / "tiko-editor.rsa.pub")
    return package_path


def ensure_rpm_builder(distro: str) -> None:
    if shutil.which("rpmbuild"):
        return
    if distro == "opensuse":
        run(["zypper", "--non-interactive", "install", "rpm-build"])
    else:
        run(["dnf", "install", "-y", "rpm-build"])


def package_rpm(
    package_root: Path,
    output_dir: Path,
    version: str,
    distro: str,
) -> Path:
    ensure_rpm_builder(distro)
    topdir = Path(tempfile.mkdtemp(prefix="tiko-rpm-build-"))
    for directory in ("BUILD", "BUILDROOT", "RPMS", "SOURCES", "SPECS", "SRPMS"):
        (topdir / directory).mkdir()
    spec = topdir / "SPECS" / "tiko-editor.spec"
    root_path = str(package_root)
    spec.write_text(
        textwrap.dedent(
            f'''\
            Name: tiko-editor
            Version: {version}
            Release: 1%{{?dist}}
            Summary: FreeBASIC native code editor
            License: GPL-3.0-or-later
            Requires: freebasic >= {FREEBASIC_MINIMUM_VERSION}

            %description
            Tiko Editor provides source editing, project management, and F5
            compile/run support using the installed FreeBASIC compiler.

            %prep

            %build

            %install
            rm -rf %{{buildroot}}
            mkdir -p %{{buildroot}}/opt %{{buildroot}}/usr/bin %{{buildroot}}/usr/share/doc
            cp -a {root_path}/opt/tiko-editor %{{buildroot}}/opt/
            cp -a {root_path}/usr/bin/tiko-editor %{{buildroot}}/usr/bin/
            cp -a {root_path}/usr/share/doc/tiko-editor %{{buildroot}}/usr/share/doc/

            %files
            /opt/tiko-editor
            /usr/bin/tiko-editor
            /usr/share/doc/tiko-editor
            '''
        ),
        encoding="utf-8",
    )
    run(["rpmbuild", "--define", f"_topdir {topdir}", "-bb", str(spec)])
    packages = sorted((topdir / "RPMS").rglob("tiko-editor-*.rpm"))
    if len(packages) != 1:
        raise ValueError(f"rpmbuild produced {len(packages)} Tiko RPMs")
    package_path = output_dir / packages[0].name
    shutil.copy2(packages[0], package_path)
    return package_path


def package_arch(
    package_root: Path,
    output_dir: Path,
    version: str,
    arch: str,
) -> Path:
    run(["pacman", "-S", "--noconfirm", "--needed", "base-devel"])
    work_root = Path(tempfile.mkdtemp(prefix="tiko-arch-build-"))
    build_dir = work_root / "tiko-editor-build"
    build_dir.mkdir()
    source_root = work_root / f"tiko-editor-{version}"
    shutil.copytree(package_root, source_root, symlinks=True)

    # Keep this UTF-8 basename out of the package payload paths. Some Arch
    # ARM and RISC-V pacman builds stop extracting later files at that member,
    # which leaves the launcher and settings missing. The install hook restores
    # the filename after pacman extracts the ASCII paths.
    spanish_catalog = (
        source_root / "opt" / "tiko-editor" / "settings" / "languages" / "español.lang"
    )
    if not spanish_catalog.is_file():
        raise ValueError(f"required Spanish language catalog is missing: {spanish_catalog}")
    spanish_catalog.rename(spanish_catalog.with_name("spanish.lang.payload"))

    source_archive = build_dir / f"tiko-editor-{version}.tar.xz"
    with tarfile.open(source_archive, "w:xz", preset=1) as archive:
        archive.add(source_root, arcname=source_root.name, recursive=True)
    source_hash = hashlib.sha256(source_archive.read_bytes()).hexdigest()
    install_script = build_dir / "tiko-editor.install"
    install_script.write_text(
        """restore_spanish_catalog() {
    local language_directory=/opt/tiko-editor/settings/languages
    local payload="$language_directory/spanish.lang.payload"
    if [[ -f "$payload" ]]; then
        install -m 0644 "$payload" "$language_directory/español.lang"
    fi
}

post_install() {
    restore_spanish_catalog
}

post_upgrade() {
    restore_spanish_catalog
}

pre_remove() {
    rm -f /opt/tiko-editor/settings/languages/español.lang
}
""",
        encoding="utf-8",
    )
    (build_dir / "PKGBUILD").write_text(
        textwrap.dedent(
            f'''\
            pkgname=tiko-editor
            pkgver={version}
            pkgrel=1
            pkgdesc='FreeBASIC native code editor'
            arch=('{arch}')
            url='https://github.com/PaulSquires/tiko'
            license=('GPL-3.0-or-later')
            depends=('freebasic>={FREEBASIC_MINIMUM_VERSION}')
            install='tiko-editor.install'
            source=("tiko-editor-$pkgver.tar.xz")
            sha256sums=('{source_hash}')

            package() {{
                install -d "$pkgdir/opt/tiko-editor" "$pkgdir/usr/bin" \\
                    "$pkgdir/usr/share/doc/tiko-editor"
                cp -a "$srcdir/tiko-editor-$pkgver/opt/tiko-editor/." \\
                    "$pkgdir/opt/tiko-editor/"
                cp -a "$srcdir/tiko-editor-$pkgver/usr/bin/tiko-editor" \\
                    "$pkgdir/usr/bin/"
                cp -a "$srcdir/tiko-editor-$pkgver/usr/share/doc/tiko-editor/." \\
                    "$pkgdir/usr/share/doc/tiko-editor/"
            }}
            '''
        ),
        encoding="utf-8",
    )

    if subprocess.run(
        ["getent", "passwd", "tiko-pkgbuild"],
        check=False,
        stdout=subprocess.DEVNULL,
    ).returncode != 0:
        run(["useradd", "--create-home", "--shell", "/bin/bash", "tiko-pkgbuild"])
    run(["chown", "-R", "tiko-pkgbuild:tiko-pkgbuild", str(work_root)])
    run(
        [
            "su",
            "-s",
            "/bin/bash",
            "tiko-pkgbuild",
            "-c",
            f"cd {build_dir} && makepkg --force --noconfirm --nodeps",
        ]
    )
    packages = sorted(build_dir.glob(f"tiko-editor-{version}-1-*.pkg.tar.*"))
    if len(packages) != 1:
        raise ValueError(f"makepkg produced {len(packages)} Tiko packages")
    package_path = output_dir / packages[0].name
    shutil.copy2(packages[0], package_path)
    return package_path


def package_slackware(
    package_root: Path,
    output_dir: Path,
    version: str,
    arch: str,
) -> Path:
    if not shutil.which("makepkg"):
        raise ValueError("Slackware makepkg is unavailable")
    work_root = Path(tempfile.mkdtemp(prefix="tiko-slackware-package-"))
    package_files = work_root / "root"
    package_files.mkdir()
    shutil.copytree(
        package_root,
        package_files,
        dirs_exist_ok=True,
        symlinks=True,
    )
    install_dir = package_files / "install"
    install_dir.mkdir(parents=True, exist_ok=True)
    description_lines = [
        "tiko-editor: Tiko Editor (FreeBASIC native code editor)",
        "tiko-editor:",
        "tiko-editor: Tiko provides source editing and F5 compile/run support",
        "tiko-editor: using the installed FreeBASIC compiler.",
    ]
    description_lines.extend(["tiko-editor:"] * (11 - len(description_lines)))
    (install_dir / "slack-desc").write_text(
        "\n".join(description_lines) + "\n",
        encoding="utf-8",
    )
    slack_arch = {"armv7l": "armv7l"}.get(arch, arch)
    package_path = output_dir / f"tiko-editor-{version}-{slack_arch}-1.txz"
    run(["makepkg", "-l", "y", "-c", "n", str(package_path)], cwd=package_files)
    return package_path


def write_checksum(package_path: Path) -> None:
    digest = hashlib.sha256(package_path.read_bytes()).hexdigest()
    checksum_path = package_path.with_suffix(package_path.suffix + ".sha256")
    checksum_path.write_text(
        f"{digest}  {package_path.name}\n",
        encoding="ascii",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--family", choices=FAMILIES, required=True)
    parser.add_argument("--distro", required=True)
    parser.add_argument("--release", required=True)
    parser.add_argument("--arch", required=True)
    args = parser.parse_args()

    source_root = args.source_root.resolve(strict=True)
    output_dir = args.output_dir.resolve()
    version = read_version(source_root)
    for value, label in (
        (args.distro, "distro"),
        (args.release, "release"),
        (args.arch, "architecture"),
    ):
        validate_target_component(value, label)
    output_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="tiko-native-linux-stage-") as temporary:
        package_root = Path(temporary) / "root"
        package_root.mkdir()
        stage_tree(source_root, package_root, version, args.distro, args.release, args.arch)
        builders = {
            "deb": lambda: package_deb(package_root, output_dir, version, args.arch),
            "apk": lambda: package_apk(package_root, output_dir, version, args.arch),
            "rpm": lambda: package_rpm(package_root, output_dir, version, args.distro),
            "archlinux": lambda: package_arch(package_root, output_dir, version, args.arch),
            "slackware": lambda: package_slackware(package_root, output_dir, version, args.arch),
        }
        package_path = builders[args.family]()
    write_checksum(package_path)
    checksum = package_path.with_suffix(package_path.suffix + ".sha256").read_text(
        encoding="ascii"
    ).split()[0]
    print(f"Created native {args.family} package: {package_path}")
    print(f"SHA-256: {checksum}")


if __name__ == "__main__":
    main()

# end of package-native-linux.py
