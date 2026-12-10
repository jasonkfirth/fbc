#!/usr/bin/env python3
"""
Project: Tiko Editor native BSD package tools
--------------------------------------------

File: package-bsd-native.py

Purpose:

    Create a Tiko package using the native package tools on a BSD guest.

Responsibilities:

    - stage Tiko under the system's local package prefix
    - create FreeBSD/DragonFly pkg, OpenBSD pkg_add, or NetBSD pkgsrc packages
    - record the FreeBASIC runtime dependency and package checksum

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - VM startup or package installation
    - Linux, Haiku, macOS, or Solaris package formats
"""

from __future__ import annotations

import argparse
import hashlib
import re
import shutil
import subprocess
import tempfile
from datetime import datetime, timezone
from pathlib import Path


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


def run(command: list[str]) -> str:
	result = subprocess.run(
		command,
		check=False,
		text=True,
		stdout=subprocess.PIPE,
		stderr=subprocess.STDOUT,
	)
	if result.returncode != 0:
		output = result.stdout.strip()
		detail = f"\n{output}" if output else ""
		raise RuntimeError(
			f"command failed with status {result.returncode}: "
			f"{' '.join(command)}{detail}"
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


def freebasic_version(os_name: str) -> str:
    if os_name in ("freebsd", "dragonfly"):
        command = ["pkg", "query", "%v", "freebasic"]
        result = subprocess.run(
            command,
            check=False,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        version = result.stdout.strip()
    elif os_name == "netbsd":
        command = ["pkg_info", "-a"]
        result = subprocess.run(
            command,
            check=False,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        version = ""
        for line in result.stdout.splitlines():
            package_name = line.split(maxsplit=1)[0] if line.strip() else ""
            if package_name.startswith("freebasic-"):
                version = package_name.removeprefix("freebasic-")
                break
    else:
        result = subprocess.run(
            ["pkg_info", "-a"],
            check=False,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        version = ""
        for line in result.stdout.splitlines():
            package_name = line.split(maxsplit=1)[0] if line.strip() else ""
            if package_name.startswith("freebasic-"):
                version = package_name.removeprefix("freebasic-")
                break
    if not version:
        raise ValueError("the native FreeBASIC package is not installed")
    return version


def stage_tree(source_root: Path, package_root: Path, os_name: str) -> str:
    prefix = "/usr/pkg" if os_name == "netbsd" else "/usr/local"
    local_prefix = package_root / prefix.lstrip("/")
    app_root = local_prefix / "lib" / "tiko-editor"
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

    command_link = local_prefix / "bin" / "tiko-editor"
    command_link.parent.mkdir(parents=True, exist_ok=True)
    command_link.symlink_to(f"{prefix}/lib/tiko-editor/bin/tiko")
    notes = local_prefix / "share" / "doc" / "tiko-editor" / "PACKAGE.txt"
    notes.parent.mkdir(parents=True, exist_ok=True)
    notes.write_text(
        f"Tiko Editor {read_version(source_root)}\n"
        "Install FreeBASIC separately to use F5 compiler integration.\n",
        encoding="utf-8",
    )
    return prefix


def file_list(package_root: Path, prefix: str) -> list[str]:
    prefix_root = package_root / prefix.lstrip("/")
    entries = sorted(
        path.relative_to(prefix_root).as_posix()
        for path in prefix_root.rglob("*")
        if path.is_file() or path.is_symlink()
    )
    return [f"@cwd {prefix}", *entries]


def dependency_version(os_name: str, installed_version: str) -> str:
    if os_name in ("freebsd", "dragonfly"):
        return installed_version
    if os_name == "netbsd":
        return installed_version
    return installed_version


def create_pkgng(package_root: Path, package_meta: Path, output_dir: Path,
                 version: str, os_name: str, prefix: str) -> Path:
    installed_fbc = freebasic_version(os_name)
    pkg_version = f"{version}_1"
    manifest = package_meta / "+MANIFEST"
    manifest.write_text(
        "\n".join(
            (
                'name: "tiko-editor"',
                f'version: "{pkg_version}"',
                'origin: "editors/tiko-editor"',
                'comment: "Tiko Editor"',
                'maintainer: "Tiko Editor maintainers"',
                'www: "https://github.com/PaulSquires/tiko"',
                f'prefix: "{prefix}"',
                'licenses: ["GPLv3+"]',
                'licenselogic: "single"',
                'categories: ["editors"]',
                "deps: {",
                '  "freebasic": { "origin": "lang/freebasic", '
                f'"version": "{dependency_version(os_name, installed_fbc)}" }}',
                "}",
                "desc: <<EOD",
                "Tiko Editor provides source editing, project management, and F5",
                "compile/run support using the installed FreeBASIC compiler.",
                "EOD",
                "",
            )
        ),
        encoding="utf-8",
    )
    plist = package_meta / "+plist"
    plist.write_text("\n".join(file_list(package_root, prefix)) + "\n", encoding="utf-8")
    command = ["pkg", "create"]
    if os_name == "dragonfly":
        # DragonFly's pkg configuration can select zstd even when no zstd
        # executable is installed in the build VM.  Use pkg's xz format here.
        command.extend(["-f", "txz"])
    command.extend(
        ["-m", str(package_meta), "-r", str(package_root),
         "-p", str(plist), "-o", str(output_dir)]
    )
    run(command)
    packages = sorted(output_dir.glob(f"tiko-editor-{pkg_version}.pkg"))
    if len(packages) != 1:
        raise ValueError(f"pkg create produced {len(packages)} Tiko packages")
    return packages[0]


def create_openbsd(package_root: Path, package_meta: Path, output_dir: Path,
                   version: str, prefix: str) -> Path:
    installed_fbc = freebasic_version("openbsd")
    package_name = f"tiko-editor-{version}"
    contents = package_meta / "+CONTENTS"
    contents.write_text(
        "\n".join(
            (
                *file_list(package_root, prefix),
                "",
            )
        ),
        encoding="utf-8",
    )
    comment = package_meta / "+COMMENT"
    comment.write_text("Tiko Editor\n", encoding="utf-8")
    description = package_meta / "+DESC"
    description.write_text(
        "Tiko Editor with native FreeBASIC F5 integration.\n"
        f"Requires FreeBASIC {installed_fbc} for compiler integration.\n",
        encoding="utf-8",
    )
    package_path = output_dir / f"{package_name}.tgz"
    run(
        [
            "pkg_create",
            "-B",
            str(package_root),
            "-f",
            str(contents),
            "-d",
            str(description),
            "-D",
            "COMMENT=Tiko Editor",
            "-D",
            "MAINTAINER=Tiko Editor maintainers",
            "-P",
            f"lang/freebasic:freebasic-{installed_fbc}:freebasic-{installed_fbc}",
            "-p",
            prefix,
            str(package_path),
        ]
    )
    return package_path


def create_netbsd(package_root: Path, package_meta: Path, output_dir: Path,
                  version: str, prefix: str, arch: str) -> Path:
    installed_fbc = freebasic_version("netbsd")
    os_version = subprocess.check_output(["uname", "-r"], text=True).strip()
    build_host = subprocess.check_output(["uname", "-n"], text=True).strip()
    package_name = f"tiko-editor-{version}"
    contents = package_meta / "+CONTENTS"
    contents.write_text(
        "\n".join((f"@name {package_name}", *file_list(package_root, prefix), "")),
        encoding="utf-8",
    )
    comment = package_meta / "+COMMENT"
    comment.write_text("Tiko Editor\n", encoding="utf-8")
    description = package_meta / "+DESC"
    description.write_text(
        "Tiko Editor with native FreeBASIC F5 integration.\n",
        encoding="utf-8",
    )
    build_info = package_meta / "+BUILD_INFO"
    build_info.write_text(
        "ABI=\n"
        f"BUILD_DATE={datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S +0000')}\n"
        f"BUILD_HOST=NetBSD {build_host} {os_version}\n"
        f"LOCALBASE={prefix}\n"
        f"MACHINE_ARCH={arch}\n"
        f"OBJECT_FMT=ELF\nOPSYS=NetBSD\nOS_VERSION={os_version}\n"
        "PKGTOOLS_VERSION=20091115\n"
        "_USE_DESTDIR=user-destdir\n",
        encoding="utf-8",
    )
    package_path = output_dir / f"{package_name}.tgz"
    run(
        [
            "pkg_create",
            "-B",
            str(build_info),
            "-c",
            str(comment),
            "-d",
            str(description),
            "-f",
            str(contents),
            "-P",
            f"freebasic>={installed_fbc}",
            "-p",
            str(package_root / prefix.lstrip("/")),
            "-I",
            prefix,
            str(package_path),
        ]
    )
    return package_path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--os", choices=("freebsd", "dragonfly", "openbsd", "netbsd"), required=True)
    parser.add_argument("--release", required=True)
    parser.add_argument("--arch", required=True)
    args = parser.parse_args()

    source_root = args.source_root.resolve(strict=True)
    output_dir = args.output_dir.resolve()
    version = read_version(source_root)
    for value, label in ((args.release, "release"), (args.arch, "architecture")):
        if re.fullmatch(r"[A-Za-z0-9._+-]+", value) is None:
            raise ValueError(f"invalid {label}: {value}")
    output_dir.mkdir(parents=True, exist_ok=True)
    prefix = "/usr/pkg" if args.os == "netbsd" else "/usr/local"

    with tempfile.TemporaryDirectory(prefix="tiko-native-bsd-stage-") as temporary:
        temp_root = Path(temporary)
        package_root = temp_root / "pkgroot"
        package_meta = temp_root / "pkgmeta"
        package_root.mkdir()
        package_meta.mkdir()
        prefix = stage_tree(source_root, package_root, args.os)
        if args.os in ("freebsd", "dragonfly"):
            package_path = create_pkgng(
                package_root, package_meta, output_dir, version, args.os, prefix
            )
        elif args.os == "openbsd":
            package_path = create_openbsd(
                package_root, package_meta, output_dir, version, prefix
            )
        else:
            package_path = create_netbsd(
                package_root, package_meta, output_dir, version, prefix, args.arch
            )
    digest = hashlib.sha256(package_path.read_bytes()).hexdigest()
    checksum_path = package_path.with_suffix(package_path.suffix + ".sha256")
    checksum_path.write_text(f"{digest}  {package_path.name}\n", encoding="ascii")
    print(f"Created native {args.os} package: {package_path}")
    print(f"SHA-256: {digest}")


if __name__ == "__main__":
    main()

# end of package-bsd-native.py
