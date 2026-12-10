#!/usr/bin/env python3
"""
Project: Tiko Editor native illumos package tools
-------------------------------------------------

File: package-illumos-ips.py

Purpose:

    Publish Tiko Editor as an IPS package for OpenIndiana and illumos.

Responsibilities:

    - stage the editor under /usr/local
    - record the installed FreeBASIC package as an IPS dependency
    - publish the package into an IPS repository and create a .p5p archive

This file intentionally does NOT contain:

    - FreeBASIC or Tiko compilation
    - VM provisioning or package installation
    - F5 behavior qualification
"""

from __future__ import annotations

import argparse
import hashlib
import re
import shutil
import subprocess
import tempfile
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
PACKAGE_NAME = "desktop/tiko-editor"
PREFIX = "/usr/local"
# Revision 2 added xterm; revision 3 puts the local compiler on the app's PATH.
DEFAULT_PACKAGE_REVISION = "3"


def run(command: list[str], *, cwd: Path | None = None) -> str:
    result = subprocess.run(
        command,
        cwd=cwd,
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
            f"{command!r}{detail}"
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


def installed_freebasic_fmri() -> str:
    output = run(["pkg", "list", "-Hv", "--no-refresh", "lang/freebasic"])
    for line in output.splitlines():
        fields = line.split()
        if len(fields) >= 2 and fields[0].startswith("pkg://"):
            if fields[1].startswith("i"):
                return fields[0]
    raise ValueError("the native FreeBASIC IPS package is not installed")


def stage_tree(source_root: Path, package_root: Path, version: str) -> None:
    app_root = package_root / PREFIX.lstrip("/") / "lib" / "tiko-editor"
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

    command_link = package_root / PREFIX.lstrip("/") / "bin" / "tiko-editor"
    command_link.parent.mkdir(parents=True, exist_ok=True)
    command_link.write_text(
        "#!/bin/sh\n"
        "PATH=/usr/local/bin:${PATH:-/usr/bin:/bin}\n"
        "export PATH\n"
        "exec /usr/local/lib/tiko-editor/bin/tiko \"$@\"\n",
        encoding="ascii",
    )
    command_link.chmod(0o755)

    package_notes = (
        package_root
        / PREFIX.lstrip("/")
        / "share"
        / "doc"
        / "tiko-editor"
        / "PACKAGE.txt"
    )
    package_notes.parent.mkdir(parents=True, exist_ok=True)
    package_notes.write_text(
        f"Tiko Editor {version}\n"
        "FreeBASIC is installed as an IPS dependency for F5 compiler integration.\n",
        encoding="utf-8",
    )


def create_manifest(
    stage_root: Path, package_fmri: str, freebasic_fmri: str, path: Path
) -> None:
    generated = run(["pkgsend", "generate", str(stage_root)])
    actions = [
        line
        for line in generated.splitlines()
        if re.search(r"\s+path=(?:usr|usr/local)$", line) is None
    ]
    if not actions:
        raise ValueError("pkgsend did not generate any package file actions")

    metadata = (
        f"set name=pkg.fmri value={package_fmri}\n"
        'set name=pkg.summary value="Tiko Editor"\n'
        'set name=pkg.description value="Tiko Editor with FreeBASIC F5 integration"\n'
        f"depend type=require fmri={freebasic_fmri}\n"
        "depend type=require fmri=pkg://openindiana.org/terminal/xterm\n"
    )
    path.write_text(metadata + "\n".join(actions) + "\n", encoding="utf-8")


def package_is_published(repository: Path, package_fmri: str) -> bool:
    encoded_name = PACKAGE_NAME.replace("/", "%2F")
    manifest_dir = (
        repository
        / "publisher"
        / "local"
        / "pkg"
        / encoded_name
    )
    if not manifest_dir.is_dir():
        return False
    return any(
        manifest.is_file()
        and f"set name=pkg.fmri value={package_fmri}" in
        manifest.read_text(encoding="utf-8", errors="replace")
        for manifest in manifest_dir.iterdir()
    )


def publish_package(
    stage_root: Path, repository: Path, manifest: Path, package_fmri: str
) -> None:
    if not package_is_published(repository, package_fmri):
        repository_uri = f"file://{repository.resolve()}"
        run(
            [
                "pkgsend",
                "-s",
                repository_uri,
                "publish",
                "-d",
                str(stage_root),
                str(manifest),
            ]
        )
        run(["pkgrepo", "-s", str(repository), "refresh"])


def create_archive(repository: Path, archive_path: Path, package_fmri: str) -> str:
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    temporary_archive = archive_path.with_name(archive_path.name + ".tmp")
    temporary_archive.unlink(missing_ok=True)
    repository_uri = f"file://{repository.resolve()}"
    run(
        [
            "pkgrecv",
            "-s",
            repository_uri,
            "-a",
            "-d",
            str(temporary_archive),
            package_fmri,
        ]
    )
    if not temporary_archive.is_file() or temporary_archive.stat().st_size == 0:
        raise ValueError("pkgrecv did not create a non-empty IPS archive")
    temporary_archive.replace(archive_path)
    digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    checksum_path = archive_path.with_suffix(archive_path.suffix + ".sha256")
    checksum_path.write_text(
        f"{digest}  {archive_path.name}\n", encoding="ascii"
    )
    return digest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", required=True, type=Path)
    parser.add_argument("--repository", required=True, type=Path)
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--revision", default=DEFAULT_PACKAGE_REVISION)
    args = parser.parse_args()

    source_root = args.source_root.resolve(strict=True)
    repository = args.repository.resolve(strict=True)
    archive_path = args.archive.resolve()
    if re.fullmatch(r"[0-9]+", args.revision) is None or int(args.revision) < 1:
        raise ValueError("package revision must be a positive integer")
    version = read_version(source_root)
    freebasic_fmri = installed_freebasic_fmri()
    package_fmri = f"pkg://local/{PACKAGE_NAME}@{version},5.11-{args.revision}"

    with tempfile.TemporaryDirectory(prefix="tiko-illumos-stage-") as temporary:
        temporary_root = Path(temporary)
        stage_root = temporary_root / "pkgroot"
        stage_root.mkdir()
        stage_tree(source_root, stage_root, version)
        manifest = temporary_root / "manifest.p5m"
        create_manifest(stage_root, package_fmri, freebasic_fmri, manifest)
        publish_package(stage_root, repository, manifest, package_fmri)

    digest = create_archive(repository, archive_path, package_fmri)
    print(f"Created native IPS package: {archive_path}")
    print(f"Package FMRI: {package_fmri}")
    print(f"FreeBASIC dependency: {freebasic_fmri}")
    print(f"SHA-256: {digest}")


if __name__ == "__main__":
    main()

# end of package-illumos-ips.py
