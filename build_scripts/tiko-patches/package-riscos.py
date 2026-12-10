#!/usr/bin/env python3
"""
Project: Tiko Editor RISC OS package tools
------------------------------------------

File: package-riscos.py

Purpose:

    Stage and verify the downloadable RISC OS Tiko package.

Responsibilities:

    - include the AIF executable and the editor's runtime assets
    - keep the linker ELF under a distinct name from the AIF file
    - preserve RISC OS filetypes while creating the ZIP archive
    - verify the archive before replacing the published package

This file intentionally does NOT contain:

    - FreeBASIC or Tiko compilation
    - RISC OS emulator setup or launch automation
    - the separate FreeBASIC RiscPkg archive
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
RISCOS_ZIP = ROOT / "build_scripts" / "riscos-zip.py"
RISCOS_LAUNCHER = Path(__file__).resolve().parent / "riscos" / "!Run"


def stage_package(
    source_root: Path,
    stage: Path,
    dependency_packages: list[Path],
) -> None:
    required_files = ("LICENSE", "README.md")
    for filename in required_files:
        source = source_root / filename
        if not source.is_file():
            raise ValueError(f"missing RISC OS package file: {source}")
        shutil.copy2(source, stage / filename)

    for dirname in ("LICENSES", "bin", "settings"):
        source = source_root / dirname
        if not source.is_dir():
            raise ValueError(f"missing RISC OS package directory: {source}")
        shutil.copytree(source, stage / dirname)

    shutil.copy2(RISCOS_LAUNCHER, stage / "!Run,feb")

    if dependency_packages:
        toolchains = stage / "toolchains"
        toolchains.mkdir()
        for dependency in dependency_packages:
            if dependency.suffix.lower() != ".zip":
                raise ValueError(
                    "RISC OS dependency packages must use the .zip extension"
                )
            shutil.copy2(dependency, toolchains / (dependency.name + ",ddc"))

    elf_path = stage / "bin" / "tiko"
    aif_path = stage / "bin" / "Tiko,ff8"
    if not elf_path.is_file():
        raise ValueError(f"missing RISC OS linker output: {elf_path}")
    if not aif_path.is_file():
        raise ValueError(f"missing RISC OS AIF executable: {aif_path}")

    # RISC OS names are case-insensitive.  Do not package the ELF as "tiko"
    # beside the launchable AIF "Tiko,ff8", because both map to the same leaf.
    elf_path.rename(stage / "bin" / "tiko-elf,e1f")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--dependency-package",
        action="append",
        default=[],
        type=Path,
        help="include a RiscPkg ZIP in the Tiko ZIP (repeatable)",
    )
    parser.add_argument("--version", default="1.3.2")
    args = parser.parse_args()

    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.version):
        parser.error("--version must have the form MAJOR.MINOR.PATCH")

    source_root = args.source_root.resolve(strict=True)
    dependency_packages = [path.resolve(strict=True) for path in args.dependency_package]
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    if not RISCOS_ZIP.is_file():
        raise SystemExit(f"missing RISC OS ZIP tool: {RISCOS_ZIP}")

    output_zip = output_dir / f"Tiko-Editor-{args.version}-riscos-arm.zip"
    with tempfile.TemporaryDirectory(
        prefix=".tiko-riscos-package-", dir=output_dir
    ) as temporary_name:
        temporary_dir = Path(temporary_name)
        stage = temporary_dir / "package"
        stage.mkdir()
        staged_zip = temporary_dir / output_zip.name
        stage_package(source_root, stage, dependency_packages)

        subprocess.run(
            [sys.executable, str(RISCOS_ZIP), "create", str(stage), str(staged_zip)],
            check=True,
        )
        subprocess.run(
            [
                sys.executable,
                str(RISCOS_ZIP),
                "check",
                str(staged_zip),
                "--require",
                "!Run=feb",
                "--require",
                "bin/Tiko=ff8",
                "--require",
                "bin/tiko-elf=e1f",
            ],
            check=True,
        )
        os.replace(staged_zip, output_zip)

    print(f"RISC OS Tiko package ready: {output_zip}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


# end of package-riscos.py
