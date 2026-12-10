#!/usr/bin/env python3
"""
Project: Tiko Editor Windows CE package tools
--------------------------------------------

File: package-wince.py

Purpose:

    Assemble the Windows CE Tiko editor package with its host build bridge.

Responsibilities:

    - copy the native CE editor and runtime assets into a package tree
    - include the CE bridge client and host-side compiler tools
    - document the host requirements and CE console-window limitation
    - verify the output ZIP and write its SHA-256 checksum

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - Windows CE ROM components such as cmd.exe
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tempfile
import tarfile
import zipfile


README_ARM = """Tiko Editor for Windows CE ARM
==============================

This package contains the native Tiko ARM executable, its runtime assets, and
the Windows CE FBC bridge client. The bridge submits F5 build requests to a
host-side Linux compiler through the shared Storage Card. Install Tiko under
\\Storage Card\\Tiko so its default compiler path finds the bridge client.

On the Linux host, extract the included FreeBASIC and CeGCC archives, then run
the included host bridge service with the CERF shared-folder path and the
fbc-wince-arm wrapper. For the standard CERF image, extract CeGCC to
/opt/cegcc-arm and keep the package folder visible as the Storage Card share:

    tar -xJf Tiko/toolchains/CeGCC-9.3.0-host-linux-x86_64.tar.xz -C /opt
    unzip -q Tiko/toolchains/FreeBASIC-host-linux-x86_64.zip -d /opt
    python3 Tiko/toolchains/tiko-fbc-host-bridge.py \\
        --share /path/to/CERF/share \\
        --compiler /opt/FreeBASIC-1.20.6-r5-wince-arm-cross-linux-x86_64/bin/fbc-wince-arm \\
        --tool-prefix /opt/cegcc-arm/bin/arm-mingw32ce-

Keep that service running while building from Tiko. It compiles sources from
the shared Storage Card and returns the log and exit status to the editor.
Projects and source files used for F5 must be on the Storage Card.

F5 starts GUI programs directly. Console F5 requires the Windows CE Console
Window component at \\Windows\\cmd.exe. This package does not include that OS
component; install it in your CE image from your device or OEM package. Without
it, Tiko reports that Console Window is missing.
"""


README_MIPS = """Tiko Editor for Windows CE MIPS
================================

This package contains the native Tiko MIPS executable, its runtime assets, and
the Windows CE FBC bridge client. The bridge submits F5 build requests to a
host-side Linux compiler through the shared Storage Card. Install Tiko under
\\Storage Card\\Tiko so its default compiler path finds the bridge client.

On the Linux host, extract the included MIPS FreeBASIC SDK and run the included
host bridge service with the CERF shared-folder path and its MIPS compiler:

    unzip -q Tiko/toolchains/FreeBASIC-MIPS-cross-linux-x86_64.zip -d /opt
    python3 Tiko/toolchains/tiko-fbc-host-bridge.py \\
        --share /path/to/CERF/share \\
        --compiler /opt/FreeBASIC-1.20.6-r6-wince-mips-cross-linux-x86_64/bin/fbc-wince-mips

The MIPS SDK includes its target linker, libraries, and headers. Host Clang is
required. Keep the host bridge running while building from Tiko. Projects and
source files used for F5 must be on the Storage Card.

F5 starts GUI programs directly. Console F5 requires the Windows CE Console
Window component at \\Windows\\cmd.exe. This package does not include that OS
component; install it in your CE image from your device or OEM package. Without
it, Tiko reports that Console Window is missing.
"""


def validate_ce_pe(path: Path, description: str, arch: str) -> None:
    executable_data = path.read_bytes()
    if len(executable_data) < 64 or executable_data[:2] != b"MZ":
        raise ValueError(f"{description} is not a PE file")
    pe_offset = int.from_bytes(executable_data[0x3C:0x40], "little")
    if (pe_offset + 6 > len(executable_data) or
            executable_data[pe_offset:pe_offset + 4] != b"PE\0\0"):
        raise ValueError(f"{description} has an invalid PE header")
    machine = int.from_bytes(executable_data[pe_offset + 4:pe_offset + 6], "little")
    if arch == "arm":
        valid_machines = (0x01C0, 0x01C4)
    else:
        valid_machines = (0x0166,)
    if machine not in valid_machines:
        raise ValueError(f"{description} is not a Windows CE {arch.upper()} executable")


def validate_cegcc_archive(cegcc_archive: Path) -> None:
    required_tools = (
        "cegcc-arm/bin/arm-mingw32ce-gcc",
        "cegcc-arm/bin/arm-mingw32ce-as",
        "cegcc-arm/bin/arm-mingw32ce-ld",
        "cegcc-arm/bin/arm-mingw32ce-ar",
    )
    with tarfile.open(cegcc_archive, "r:xz") as archive:
        members = {member.name for member in archive.getmembers()}
        missing = set(required_tools).difference(members)
        if missing:
            raise ValueError("CeGCC archive is missing: " + ", ".join(sorted(missing)))


def create_package(
    arch: str,
    editor_root: Path,
    cross_sdk: Path,
    bridge_client: Path,
    host_bridge: Path,
    cegcc_archive: Path | None,
    output_zip: Path,
) -> None:
    with tempfile.TemporaryDirectory(
        prefix=".tiko-wince-package-", dir=output_zip.parent
    ) as temporary_name:
        temp_root = Path(temporary_name)
        package_root = temp_root / "Tiko"
        shutil.copytree(editor_root, package_root)

        executable = package_root / "tiko.exe"
        if not executable.is_file():
            raise ValueError(f"missing Windows CE executable: {executable}")
        validate_ce_pe(executable, "Tiko executable", arch)
        validate_ce_pe(bridge_client, "Tiko FBC bridge client", arch)
        if arch == "arm":
            if cegcc_archive is None:
                raise ValueError("the Windows CE ARM package requires its CeGCC archive")
            validate_cegcc_archive(cegcc_archive)

        with zipfile.ZipFile(cross_sdk, "r") as sdk_archive:
            corrupt_member = sdk_archive.testzip()
            if corrupt_member is not None:
                raise ValueError(f"corrupt cross-SDK ZIP member: {corrupt_member}")
            if not any(name.endswith("/README.txt") for name in sdk_archive.namelist()):
                raise ValueError("cross-SDK ZIP is missing its README")
            compiler_name = "fbc-wince-arm" if arch == "arm" else "fbc-wince-mips"
            if not any(name.endswith("/bin/" + compiler_name) for name in sdk_archive.namelist()):
                raise ValueError(f"cross-SDK ZIP is missing {compiler_name}")

        toolchains = package_root / "toolchains"
        toolchains.mkdir(parents=True, exist_ok=True)
        if arch == "arm":
            sdk_name = "FreeBASIC-host-linux-x86_64.zip"
            shutil.copy2(cross_sdk, toolchains / sdk_name)
        else:
            sdk_name = "FreeBASIC-MIPS-cross-linux-x86_64.zip"
            shutil.copy2(cross_sdk, toolchains / sdk_name)
        shutil.copy2(host_bridge, toolchains / "tiko-fbc-host-bridge.py")
        bridge_tools = package_root / "tools"
        bridge_tools.mkdir(parents=True, exist_ok=True)
        shutil.copy2(bridge_client, bridge_tools / "tiko-fbc-bridge.exe")
        if cegcc_archive is not None:
            shutil.copy2(
                cegcc_archive,
                toolchains / "CeGCC-9.3.0-host-linux-x86_64.tar.xz",
            )
        readme_text = README_ARM if arch == "arm" else README_MIPS
        (package_root / "README.txt").write_text(readme_text, encoding="utf-8")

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
                        if path.suffix.lower() in (".zip", ".xz")
                        else zipfile.ZIP_DEFLATED
                    )
                    archive.write(path, arcname=relative, compress_type=compression)

        with zipfile.ZipFile(output_zip, "r") as archive:
            corrupt_member = archive.testzip()
            if corrupt_member is not None:
                raise ValueError(f"corrupt Tiko ZIP member: {corrupt_member}")
            required = {
                "Tiko/tiko.exe",
                "Tiko/tools/tiko-fbc-bridge.exe",
                "Tiko/toolchains/tiko-fbc-host-bridge.py",
                "Tiko/README.txt",
                "Tiko/toolchains/" + sdk_name,
            }
            if arch == "arm":
                required.add("Tiko/toolchains/CeGCC-9.3.0-host-linux-x86_64.tar.xz")
            missing = required.difference(archive.namelist())
            if missing:
                raise ValueError("Tiko ZIP is missing: " + ", ".join(sorted(missing)))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=("arm", "mips"), default="arm")
    parser.add_argument("--editor-root", required=True, type=Path)
    parser.add_argument("--cross-sdk", required=True, type=Path)
    parser.add_argument("--bridge-client", required=True, type=Path)
    parser.add_argument("--host-bridge", required=True, type=Path)
    parser.add_argument("--cegcc-archive", type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    editor_root = args.editor_root.resolve(strict=True)
    cross_sdk = args.cross_sdk.resolve(strict=True)
    bridge_client = args.bridge_client.resolve(strict=True)
    host_bridge = args.host_bridge.resolve(strict=True)
    cegcc_archive = (
        args.cegcc_archive.resolve(strict=True)
        if args.cegcc_archive is not None
        else None
    )
    if args.arch == "arm" and cegcc_archive is None:
        parser.error("--cegcc-archive is required for --arch arm")
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    output_name = f"Tiko-Editor-1.3.2-wince-{args.arch}.zip"
    output_zip = output_dir / output_name

    with tempfile.TemporaryDirectory(prefix=".tiko-wince-output-", dir=output_dir) as name:
        temporary_zip = Path(name) / output_name
        create_package(
            args.arch, editor_root, cross_sdk, bridge_client, host_bridge,
            cegcc_archive, temporary_zip,
        )
        os.replace(temporary_zip, output_zip)

    checksum = hashlib.sha256(output_zip.read_bytes()).hexdigest()
    checksum_path = output_dir / f"{output_zip.stem}.SHA256SUMS"
    checksum_path.write_text(f"{checksum}  {output_zip.name}\n", encoding="ascii")
    aggregate_path = output_dir / "SHA256SUMS"
    aggregate: dict[str, str] = {}
    if aggregate_path.is_file():
        for line in aggregate_path.read_text(encoding="ascii").splitlines():
            fields = line.split()
            if len(fields) == 2:
                aggregate[fields[1]] = fields[0]
    aggregate[output_zip.name] = checksum
    aggregate_path.write_text(
        "".join(f"{digest}  {name}\n" for name, digest in sorted(aggregate.items())),
        encoding="ascii",
    )
    print(f"Windows CE Tiko package ready: {output_zip}")
    print(f"SHA-256: {checksum}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


# end of package-wince.py
