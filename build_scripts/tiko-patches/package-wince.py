#!/usr/bin/env python3
"""
Project: Tiko Editor Windows CE package tools
--------------------------------------------

File: package-wince.py

Purpose:

    Assemble the Windows CE Tiko editor package with the available
    Linux-hosted FreeBASIC cross-SDK.

Responsibilities:

    - copy the native CE editor and runtime assets into a package tree
    - include the CE ARM cross-SDK as a separate host-side archive
    - document the host requirements and CE console-window limitation
    - verify the output ZIP and write its SHA-256 checksum

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - a Windows CE hosted GCC or binutils toolchain
    - Windows CE ROM components such as cmd.exe
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tempfile
import zipfile


OUTPUT_NAME = "Tiko-Editor-1.3.2-wince-arm.zip"
README_TEXT = """Tiko Editor for Windows CE ARM
==============================

This package contains the native Tiko ARM executable and its runtime assets.
It also includes FreeBASIC 1.20.6 as a Linux x86_64 cross-SDK under
toolchains/FreeBASIC-host-linux-x86_64.zip.

The included FreeBASIC cross-SDK runs on Linux, not on Windows CE. It requires
the arm-mingw32ce CeGCC tools on the Linux host. The SDK README describes the
host setup and its fbc-wince-arm wrapper. A Windows CE hosted GCC, assembler,
and linker are not included, so Tiko cannot compile programs locally on CE.
Compile on Linux and copy the resulting ARM executable to the device to run it.

F5 starts GUI programs directly. Console F5 uses the image's optional
Windows CE Console Window component at \\Windows\\cmd.exe; if the component is
absent, Tiko reports that console runs need it.
"""


def create_package(editor_root: Path, cross_sdk: Path, output_zip: Path) -> None:
    with tempfile.TemporaryDirectory(
        prefix=".tiko-wince-package-", dir=output_zip.parent
    ) as temporary_name:
        temp_root = Path(temporary_name)
        package_root = temp_root / "Tiko"
        shutil.copytree(editor_root, package_root)

        executable = package_root / "tiko.exe"
        if not executable.is_file():
            raise ValueError(f"missing Windows CE executable: {executable}")
        executable_data = executable.read_bytes()
        if len(executable_data) < 64 or executable_data[:2] != b"MZ":
            raise ValueError("Tiko executable is not a PE file")
        pe_offset = int.from_bytes(executable_data[0x3C:0x40], "little")
        if (pe_offset + 6 > len(executable_data) or
                executable_data[pe_offset:pe_offset + 4] != b"PE\0\0"):
            raise ValueError("Tiko executable has an invalid PE header")

        with zipfile.ZipFile(cross_sdk, "r") as sdk_archive:
            corrupt_member = sdk_archive.testzip()
            if corrupt_member is not None:
                raise ValueError(f"corrupt cross-SDK ZIP member: {corrupt_member}")
            if not any(name.endswith("/README.txt") for name in sdk_archive.namelist()):
                raise ValueError("cross-SDK ZIP is missing its README")

        toolchains = package_root / "toolchains"
        toolchains.mkdir(parents=True, exist_ok=True)
        shutil.copy2(
            cross_sdk,
            toolchains / "FreeBASIC-host-linux-x86_64.zip",
        )
        (package_root / "README.txt").write_text(README_TEXT, encoding="utf-8")

        with zipfile.ZipFile(
            output_zip,
            mode="w",
            compression=zipfile.ZIP_DEFLATED,
            compresslevel=9,
        ) as archive:
            for path in sorted(package_root.rglob("*")):
                if path.is_file():
                    relative = path.relative_to(package_root.parent)
                    compression = (
                        zipfile.ZIP_STORED
                        if path.suffix.lower() == ".zip"
                        else zipfile.ZIP_DEFLATED
                    )
                    archive.write(path, arcname=relative, compress_type=compression)

        with zipfile.ZipFile(output_zip, "r") as archive:
            corrupt_member = archive.testzip()
            if corrupt_member is not None:
                raise ValueError(f"corrupt Tiko ZIP member: {corrupt_member}")
            required = {
                "Tiko/tiko.exe",
                "Tiko/README.txt",
                "Tiko/toolchains/FreeBASIC-host-linux-x86_64.zip",
            }
            missing = required.difference(archive.namelist())
            if missing:
                raise ValueError("Tiko ZIP is missing: " + ", ".join(sorted(missing)))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--editor-root", required=True, type=Path)
    parser.add_argument("--cross-sdk", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    editor_root = args.editor_root.resolve(strict=True)
    cross_sdk = args.cross_sdk.resolve(strict=True)
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    output_zip = output_dir / OUTPUT_NAME

    with tempfile.TemporaryDirectory(prefix=".tiko-wince-output-", dir=output_dir) as name:
        temporary_zip = Path(name) / OUTPUT_NAME
        create_package(editor_root, cross_sdk, temporary_zip)
        os.replace(temporary_zip, output_zip)

    checksum = hashlib.sha256(output_zip.read_bytes()).hexdigest()
    checksum_path = output_dir / "Tiko-Editor-1.3.2-wince-arm.SHA256SUMS"
    checksum_path.write_text(f"{checksum}  {output_zip.name}\n", encoding="ascii")
    print(f"Windows CE Tiko package ready: {output_zip}")
    print(f"SHA-256: {checksum}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


# end of package-wince.py
