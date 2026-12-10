#!/usr/bin/env python3
"""
Project: Tiko Editor AROS package tools
---------------------------------------

File: package-aros.py

Purpose:

    Replace the Tiko executable in an existing AROS PKG v1 archive and
    recreate the downloadable ZIP.

Responsibilities:

    - validate the bzip2 PKG v1 archive and its bounded file records
    - replace exactly the Tiko/Tiko executable payload
    - preserve the archive's original path byte sequences and file order
    - write and verify the PKG and ZIP before atomically publishing them

This file intentionally does NOT contain:

    - Tiko or FreeBASIC compilation
    - AROS emulator setup or package installation
    - FreeBASIC or Developer package construction
"""

from __future__ import annotations

import argparse
import bz2
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import struct
import tempfile
import zipfile


PKG_MAGIC = b"PKG\x01"
PKG_HEADER_SIZE = 8
MAX_PACKAGE_BYTES = 64 * 1024 * 1024
MAX_PATH_BYTES = 4096
MAX_PACKAGE_ENTRIES = 10000
MAX_UINT32 = (1 << 32) - 1
EXECUTABLE_PATH = b"Tiko/Tiko"
README_PATH = b"Tiko/README.txt"
AROS_ARCHES = {
    "x86_64": (2, 1, 62),
    "arm": (1, 1, 40),
    "m68k": (1, 2, 4),
}


@dataclass(frozen=True)
class PackageEntry:
    path: bytes
    payload_offset: int
    payload_size: int


def read_u32(data: bytes, offset: int) -> int:
    if offset < 0 or offset + 4 > len(data):
        raise ValueError("truncated 32-bit PKG field")
    return struct.unpack_from(">I", data, offset)[0]


def align_path_length(path_length: int) -> int:
    """Return the stored PKG path length, including zero padding semantics."""
    padded_size = (path_length + 1 + 3) & ~3
    return padded_size - 1


def parse_package(data: bytes) -> list[PackageEntry]:
    if len(data) < PKG_HEADER_SIZE or data[:4] != PKG_MAGIC:
        raise ValueError("input is not a PKG v1 archive")
    if len(data) > MAX_PACKAGE_BYTES:
        raise ValueError("uncompressed PKG exceeds the 64 MiB safety limit")
    if read_u32(data, 4) != len(data):
        raise ValueError("PKG v1 length header does not match the archive")

    entries: list[PackageEntry] = []
    paths: set[bytes] = set()
    offset = PKG_HEADER_SIZE

    while offset < len(data):
        stored_path_length = read_u32(data, offset)
        offset += 4
        if stored_path_length > MAX_PATH_BYTES:
            raise ValueError("PKG path exceeds the 4096-byte safety limit")

        padded_path_size = stored_path_length + 1
        path_end = offset + padded_path_size
        if path_end > len(data):
            raise ValueError("truncated PKG path")

        path_field = data[offset:path_end]
        terminator = path_field.find(b"\0")
        if terminator <= 0 or any(path_field[terminator:]):
            raise ValueError("PKG path is missing its zero padding")
        path = path_field[:terminator]
        if path.startswith(b"/") or b".." in path.split(b"/"):
            raise ValueError("PKG contains an unsafe path")
        if align_path_length(len(path)) != stored_path_length:
            raise ValueError("PKG path padding is not canonical")
        offset = path_end

        payload_size = read_u32(data, offset)
        offset += 4
        payload_offset = offset
        offset += payload_size
        if offset > len(data):
            raise ValueError("truncated PKG payload")
        if path in paths:
            raise ValueError("PKG contains a duplicate path")
        paths.add(path)
        entries.append(PackageEntry(path, payload_offset, payload_size))
        if len(entries) > MAX_PACKAGE_ENTRIES:
            raise ValueError("PKG contains too many file records")

    if offset != len(data):
        raise ValueError("PKG records do not end at the declared archive size")
    if EXECUTABLE_PATH not in paths:
        raise ValueError("PKG does not contain Tiko/Tiko")
    return entries


def validate_aros_executable(executable: bytes, arch: str) -> None:
    if len(executable) < 52 or executable[:4] != b"\x7fELF":
        raise SystemExit("Tiko executable is not an ELF file")
    expected_class, expected_data, expected_machine = AROS_ARCHES[arch]
    if executable[4] != expected_class or executable[5] != expected_data:
        raise SystemExit(f"Tiko executable has the wrong ELF format for AROS {arch}")
    endian = "<" if executable[5] == 1 else ">"
    elf_type, elf_machine = struct.unpack_from(endian + "HH", executable, 16)
    if executable[7] != 15 or elf_type != 1 or elf_machine != expected_machine:
        raise SystemExit(f"Tiko executable is not an AROS {arch} relocatable ELF")


def create_package(
    data: bytes,
    entries: list[PackageEntry],
    executable: bytes,
    embedded_readme: bytes,
) -> bytes:
    output_size = PKG_HEADER_SIZE
    for entry in entries:
        if entry.path == EXECUTABLE_PATH:
            payload_size = len(executable)
        elif entry.path == README_PATH:
            payload_size = len(embedded_readme)
        else:
            payload_size = entry.payload_size
        output_size += 4 + align_path_length(len(entry.path)) + 1 + 4 + payload_size
    if output_size > MAX_PACKAGE_BYTES or output_size > MAX_UINT32:
        raise ValueError("updated PKG exceeds the configured size limit")

    output = bytearray(PKG_MAGIC + struct.pack(">I", output_size))
    for entry in entries:
        stored_path_length = align_path_length(len(entry.path))
        output.extend(struct.pack(">I", stored_path_length))
        output.extend(entry.path)
        output.extend(b"\0" * (stored_path_length + 1 - len(entry.path)))

        if entry.path == EXECUTABLE_PATH:
            payload = executable
        elif entry.path == README_PATH:
            payload = embedded_readme
        else:
            payload = data[
                entry.payload_offset:entry.payload_offset + entry.payload_size
            ]

        output.extend(struct.pack(">I", len(payload)))
        output.extend(payload)

    if len(output) != output_size:
        raise ValueError("updated PKG length calculation was inconsistent")
    return bytes(output)


def write_zip(
    zip_path: Path,
    pkg_path: Path,
    readme_path: Path,
    dependency_packages: list[Path],
) -> None:
    expected_members = {"Tiko.pkg", "README.txt"}
    with zipfile.ZipFile(
        zip_path,
        mode="w",
        compression=zipfile.ZIP_DEFLATED,
        compresslevel=9,
    ) as archive:
        archive.write(pkg_path, arcname="Tiko.pkg")
        archive.write(readme_path, arcname="README.txt")
        for dependency in dependency_packages:
            member_name = "toolchains/" + dependency.name
            if member_name in expected_members:
                raise ValueError("duplicate AROS ZIP dependency: " + member_name)
            expected_members.add(member_name)
            archive.write(
                dependency,
                arcname=member_name,
                compress_type=zipfile.ZIP_STORED,
            )

    with zipfile.ZipFile(zip_path, mode="r") as archive:
        if set(archive.namelist()) != expected_members:
            raise ValueError("AROS ZIP contents do not match the package contract")
        verified_pkg = bz2.decompress(archive.read("Tiko.pkg"))
        parse_package(verified_pkg)


def update_checksum_manifest(output_dir: Path, files: list[Path]) -> None:
    manifest_path = output_dir / "SHA256SUMS"
    replaced_names = {path.name for path in files}
    lines: dict[str, str] = {}
    if manifest_path.is_file():
        for line in manifest_path.read_text(encoding="ascii").splitlines():
            fields = line.split(maxsplit=1)
            if len(fields) == 2:
                digest, filename = fields
                filename = filename.lstrip("* ")
                if filename not in replaced_names:
                    lines[filename] = digest
    for path in files:
        lines[path.name] = hashlib.sha256(path.read_bytes()).hexdigest()

    content = "".join(f"{digest}  {filename}\n" for filename, digest in sorted(lines.items()))
    with tempfile.NamedTemporaryFile(
        "w", encoding="ascii", dir=output_dir, delete=False
    ) as stream:
        stream.write(content)
        temporary_path = Path(stream.name)
    os.replace(temporary_path, manifest_path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-package", required=True, type=Path)
    parser.add_argument("--executable", required=True, type=Path)
    parser.add_argument("--readme", required=True, type=Path)
    parser.add_argument("--arch", choices=tuple(AROS_ARCHES), default="x86_64")
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--dependency-package",
        action="append",
        default=[],
        type=Path,
        help="include an installable AROS .pkg in the same ZIP (repeatable)",
    )
    parser.add_argument("--version", default="1.3.2")
    args = parser.parse_args()

    if not args.version or any(character in args.version for character in "/\\\0"):
        parser.error("--version must be a non-empty path-safe string")

    base_package = args.base_package.resolve(strict=True)
    executable_path = args.executable.resolve(strict=True)
    readme_path = args.readme.resolve(strict=True)
    dependency_packages = [path.resolve(strict=True) for path in args.dependency_package]
    for dependency in dependency_packages:
        if dependency.suffix.lower() != ".pkg":
            parser.error("--dependency-package files must use the .pkg extension")
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)

    executable = executable_path.read_bytes()
    if not executable:
        raise SystemExit("Tiko executable is empty")
    if len(executable) > MAX_PACKAGE_BYTES:
        raise SystemExit("Tiko executable exceeds the 64 MiB safety limit")
    validate_aros_executable(executable, args.arch)
    embedded_readme = readme_path.read_bytes()

    compressed_input = base_package.read_bytes()
    try:
        package_data = bz2.decompress(compressed_input)
    except OSError as error:
        raise SystemExit(f"could not decompress the base PKG: {error}") from error
    entries = parse_package(package_data)
    updated_package = create_package(
        package_data, entries, executable, embedded_readme
    )
    parse_package(updated_package)

    zip_name = f"Tiko-Editor-{args.version}-aros-{args.arch}.zip"
    pkg_name = "Tiko.pkg" if args.arch == "x86_64" else f"Tiko-{args.arch}.pkg"
    pkg_path = output_dir / pkg_name
    zip_path = output_dir / zip_name

    with tempfile.TemporaryDirectory(prefix=".tiko-aros-package-", dir=output_dir) as temp_name:
        temp_dir = Path(temp_name)
        temp_pkg = temp_dir / "Tiko.pkg"
        temp_zip = temp_dir / zip_name
        temp_pkg.write_bytes(bz2.compress(updated_package, compresslevel=9))
        write_zip(temp_zip, temp_pkg, readme_path, dependency_packages)
        os.replace(temp_pkg, pkg_path)
        os.replace(temp_zip, zip_path)
    update_checksum_manifest(output_dir, [pkg_path, zip_path])

    print(f"AROS package updated: {pkg_path}")
    print(f"AROS ZIP ready: {zip_path}")
    print(f"AROS architecture: {args.arch}")
    print(f"Replaced Tiko/Tiko with {len(executable)} bytes across {len(entries)} package files.")
    print(f"Bundled {len(dependency_packages)} dependency packages.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


# end of package-aros.py
