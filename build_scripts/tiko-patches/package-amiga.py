#!/usr/bin/env python3
"""
Project: Tiko Editor AmigaOS package tools
-----------------------------------------

File: package-amiga.py

Purpose:

    Assemble a ready-to-install AmigaOS Tiko package with its matching
    FreeBASIC compiler, runtime libraries, and GCC-Pack installer archive.

Responsibilities:

    - copy the native editor and its runtime assets into a clean package tree
    - stage compiler files from the verified FreeBASIC AmigaOS ZIP
    - configure the native compiler path without preserving local recent files
    - verify the ZIP contents and write a SHA-256 checksum

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - AmigaOS or GCC-Pack installation
    - AmigaOS ROM or NDK distribution
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import shutil
import tempfile
import zipfile


FREEBASIC_PACKAGE = "FreeBASIC-1.20.6-1-AmigaOS-m68k"
OUTPUT_NAME = "Tiko-Editor-1.3.2-amigaos-m68k.zip"


README_TEXT = """Tiko for classic AmigaOS 3.1
============================

This package contains the native 68020 Hunk editor, its runtime assets, and
FreeBASIC 1.20.6-1 with the matching AmigaOS runtime libraries and headers.
The Amiga build uses software floating point and does not require an FPU. The
editor opens an 800x600 window and supports Intuition window resizing.

Install the Tiko drawer on an Amiga-native filesystem, then create its assign
from an AmigaDOS Shell. For example, when installed as SYS:Tiko:

    Assign Tiko: SYS:Tiko
    Stack 8388608
    Tiko:Tiko Tiko:amiga-demo.bas

The included editor configuration points F5 at
Tiko:toolchains/FreeBASIC/bin/fbc and selects the native 32-bit console
profile. F5 opens NewShell for console programs and runs GUI programs without
a console window.

Before compiling, install the included
toolchains/FreeBASIC/toolchains/GCC-Pack-1.0.lha archive. GCC-Pack requires
the Amiga NDK 3.2R4 archive, which is not included here. Select the 68020
soft-float ixemul.library in its installer. The packaged compiler and
programs built with it use GCC-Pack's ixemul runtime.
The system's LIBS: assignment must also provide the standard
mathieeedoubbas.library used by ixemul. GCC-Pack creates the GG: assign used
by the bundled FreeBASIC compiler.

Keep the LICENSES, assets, settings, and toolchains directories beside the
editor executable.

The included build profile defaults to console mode. Select the native GUI
profile in Tiko's build profile list for graphical programs.
"""


def copy_package_member(
    source: zipfile.ZipFile,
    member_name: str,
    destination: Path,
) -> None:
    member_path = PurePosixPath(member_name)
    if member_path.is_absolute() or ".." in member_path.parts:
        raise ValueError(f"unsafe compiler package member: {member_name}")

    info = source.getinfo(member_name)
    if info.is_dir():
        destination.mkdir(parents=True, exist_ok=True)
        return

    destination.parent.mkdir(parents=True, exist_ok=True)
    with source.open(info, "r") as archive_file, destination.open("wb") as output:
        shutil.copyfileobj(archive_file, output)

    mode = (info.external_attr >> 16) & 0o777
    if mode:
        destination.chmod(mode)


def configure_native_settings(source: Path, destination: Path) -> None:
    settings = source.read_text(encoding="latin-1").splitlines()
    replacements = {
        # Classic AmigaOS packages do not include the curl command used by
        # Tiko's optional update check. Avoid a failed shell command at startup.
        "CheckUpdates": "0",
        "CompilerSwitches": "-prefix Tiko:toolchains/FreeBASIC",
        "FreeBASICCompiler": "Tiko:toolchains/FreeBASIC/bin/fbc",
        "LastWorkspace": "",
    }
    updated: list[str] = []
    seen: set[str] = set()

    for line in settings:
        key, separator, value = line.partition("=")
        if not separator:
            updated.append(line)
            continue
        if key.startswith("RecentFile") or key.startswith("RecentProject") or \
                key.startswith("RecentSession"):
            updated.append(key + "=")
        elif key in replacements:
            updated.append(key + "=" + replacements[key])
            seen.add(key)
        else:
            updated.append(line)
            seen.add(key)

    insertion = 0
    for key in ("CheckUpdates", "CompilerSwitches", "FreeBASICCompiler"):
        if key not in seen:
            updated.insert(insertion, key + "=" + replacements[key])
            insertion += 1

    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text("\n".join(updated) + "\n", encoding="latin-1")


def stage_freebasic_package(package_zip: Path, destination: Path) -> None:
    with zipfile.ZipFile(package_zip, "r") as archive:
        corrupt_member = archive.testzip()
        if corrupt_member is not None:
            raise ValueError(f"corrupt FreeBASIC ZIP member: {corrupt_member}")

        prefix = FREEBASIC_PACKAGE + "/"
        required = (
            prefix + "C/fbc",
            prefix + "README-AmigaOS.txt",
            prefix + "toolchains/GCC-Pack-1.0.lha",
        )
        names = set(archive.namelist())
        for required_name in required:
            if required_name not in names:
                raise ValueError(f"FreeBASIC ZIP is missing {required_name}")

        compiler_data = archive.read(prefix + "C/fbc")
        if compiler_data[:4] != b"\x00\x00\x03\xf3":
            raise ValueError("FreeBASIC compiler is not an Amiga Hunk executable")

        copy_package_member(archive, prefix + "C/fbc", destination / "bin/fbc")
        copy_package_member(
            archive,
            prefix + "README-AmigaOS.txt",
            destination / "README-AmigaOS.txt",
        )
        copy_package_member(
            archive,
            prefix + "LICENSE.txt",
            destination / "LICENSE.txt",
        )
        copy_package_member(
            archive,
            prefix + "toolchains/GCC-Pack-1.0.lha",
            destination / "toolchains/GCC-Pack-1.0.lha",
        )

        for member_name in archive.namelist():
            if member_name.startswith(prefix + "inc/"):
                relative = member_name[len(prefix):]
                copy_package_member(archive, member_name, destination / relative)
            elif member_name.startswith(prefix + "lib/freebasic/amiga-m68k/"):
                relative = member_name[len(prefix):]
                copy_package_member(archive, member_name, destination / relative)

    (destination / "bin/fbc").chmod(0o755)


def write_package_zip(package_root: Path, output_zip: Path) -> None:
    with zipfile.ZipFile(
        output_zip,
        mode="w",
        compression=zipfile.ZIP_DEFLATED,
        compresslevel=9,
    ) as archive:
        for path in sorted(package_root.rglob("*")):
            if path.is_file():
                archive.write(path, arcname=path.relative_to(package_root.parent))

    with zipfile.ZipFile(output_zip, mode="r") as archive:
        corrupt_member = archive.testzip()
        if corrupt_member is not None:
            raise ValueError(f"corrupt Tiko ZIP member: {corrupt_member}")
        required = {
            "Tiko/Tiko",
            "Tiko/README.txt",
            "Tiko/tiko-editor/tiko_native.ini",
            "Tiko/toolchains/FreeBASIC/bin/fbc",
            "Tiko/toolchains/FreeBASIC/lib/freebasic/amiga-m68k/libfb.a",
            "Tiko/toolchains/FreeBASIC/toolchains/GCC-Pack-1.0.lha",
        }
        missing = required.difference(archive.namelist())
        if missing:
            raise ValueError("Tiko ZIP is missing: " + ", ".join(sorted(missing)))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor-root", required=True, type=Path)
    parser.add_argument("--native-config", required=True, type=Path)
    parser.add_argument("--freebasic-package", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    editor_root = args.editor_root.resolve(strict=True)
    native_config = args.native_config.resolve(strict=True)
    freebasic_package = args.freebasic_package.resolve(strict=True)
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    output_zip = output_dir / OUTPUT_NAME

    with tempfile.TemporaryDirectory(prefix=".tiko-amiga-package-", dir=output_dir) as temp_name:
        temp_root = Path(temp_name)
        package_root = temp_root / "Tiko"
        shutil.copytree(editor_root, package_root)
        stage_freebasic_package(freebasic_package, package_root / "toolchains/FreeBASIC")
        configure_native_settings(
            native_config,
            package_root / "tiko-editor/tiko_native.ini",
        )
        (package_root / "README.txt").write_text(README_TEXT, encoding="utf-8")

        temporary_zip = temp_root / OUTPUT_NAME
        write_package_zip(package_root, temporary_zip)
        os.replace(temporary_zip, output_zip)

    checksum = hashlib.sha256(output_zip.read_bytes()).hexdigest()
    checksum_path = output_dir / "Tiko-Editor-1.3.2-amigaos-m68k.SHA256SUMS"
    checksum_path.write_text(f"{checksum}  {output_zip.name}\n", encoding="ascii")
    print(f"AmigaOS Tiko package ready: {output_zip}")
    print(f"SHA-256: {checksum}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


# end of package-amiga.py
