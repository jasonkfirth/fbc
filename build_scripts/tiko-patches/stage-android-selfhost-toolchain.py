#!/usr/bin/env python3
"""
Project: Tiko Android self-host package
---------------------------------------

File: stage-android-selfhost-toolchain.py

Purpose:

    Download and extract the Clang and LLD runtime dependencies used by
    Tiko's on-device FreeBASIC compiler for each supported Android ABI.

Responsibilities:

    - read the official Termux package index for ARMv7, ARM64 and x86_64
    - verify index and package checksums before extraction
    - stage isolated package roots that the universal APK builder can use

This file intentionally does NOT contain:

    - FreeBASIC compiler or Android runtime builds
    - ELF relocation or APK signing
    - Android SDK or NDK installation
"""

import argparse
import gzip
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.request import urlopen


TERMUX_ARCHITECTURES = {
    "arm": "armeabi-v7a",
    "aarch64": "arm64-v8a",
    "x86_64": "x86_64",
}

TOOLCHAIN_PACKAGES = (
    "clang",
    "libandroid-glob",
    "libc++",
    "libcompiler-rt",
    "libffi",
    "libiconv",
    "libllvm",
    "liblzma",
    "libxml2",
    "lld",
    "llvm",
    "ncurses",
    "ndk-sysroot",
    "zlib",
    "zstd",
)


def parse_arguments():
    parser = argparse.ArgumentParser(
        description="Stage verified Termux compiler packages for a universal Tiko APK."
    )
    parser.add_argument("--output-root", required=True, type=Path)
    parser.add_argument(
        "--repository",
        default="https://packages.termux.dev/apt/termux-main",
        help="Termux main repository base URL",
    )
    parser.add_argument(
        "--architectures",
        default="arm,aarch64,x86_64",
        help="Comma-separated Termux architectures",
    )
    return parser.parse_args()


def read_url(url):
    with urlopen(url, timeout=60) as response:
        return response.read()


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def parse_release_sha256(release_text):
    expected = {}
    in_sha256 = False
    for line in release_text.splitlines():
        if line == "SHA256:":
            in_sha256 = True
            continue
        if in_sha256 and line and not line[0].isspace():
            break
        if in_sha256:
            fields = line.split()
            if len(fields) == 3:
                digest, size_text, name = fields
                expected[name] = (digest, int(size_text))
    return expected


def parse_package_index(index_text):
    records = {}
    for block in index_text.split("\n\n"):
        fields = {}
        current_key = None
        for line in block.splitlines():
            if line.startswith((" ", "\t")):
                continue
            if ": " not in line:
                continue
            key, value = line.split(": ", 1)
            fields[key] = value
            current_key = key
        package_name = fields.get("Package")
        if package_name in TOOLCHAIN_PACKAGES:
            records.setdefault(package_name, []).append(fields)
    return records


def select_package_record(records, package_name, architecture):
    candidates = records.get(package_name, [])
    for candidate in candidates:
        if candidate.get("Architecture") == architecture:
            return candidate
    for candidate in candidates:
        if candidate.get("Architecture") == "all":
            return candidate
    raise ValueError(
        f"Termux package {package_name} is missing for architecture {architecture}"
    )


def download_verified_package(repository, record, destination):
    expected_hash = record.get("SHA256")
    expected_size = int(record.get("Size", "-1"))
    filename = record.get("Filename")
    if not expected_hash or not filename or expected_size < 0:
        raise ValueError("Termux package index entry lacks size, SHA256 or filename")

    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.is_file():
        content_hash = hashlib.sha256()
        content_size = 0
        with destination.open("rb") as package_file:
            while True:
                chunk = package_file.read(1024 * 1024)
                if not chunk:
                    break
                content_hash.update(chunk)
                content_size += len(chunk)
        if content_hash.hexdigest() == expected_hash and content_size == expected_size:
            return

    url = f"{repository.rstrip('/')}/{filename}"
    content_hash = hashlib.sha256()
    content_size = 0
    with tempfile.NamedTemporaryFile(
        mode="wb", prefix=".termux-package-", dir=destination.parent, delete=False
    ) as temporary_file:
        temporary_path = Path(temporary_file.name)
        with urlopen(url, timeout=120) as response:
            while True:
                chunk = response.read(1024 * 1024)
                if not chunk:
                    break
                temporary_file.write(chunk)
                content_hash.update(chunk)
                content_size += len(chunk)

    if content_hash.hexdigest() != expected_hash or content_size != expected_size:
        temporary_path.unlink(missing_ok=True)
        raise ValueError(f"checksum or size mismatch while downloading {filename}")
    os.replace(temporary_path, destination)


def stage_architecture(repository, output_root, architecture):
    repository = repository.rstrip("/")
    suite_path = f"{repository}/dists/stable"
    package_index_name = f"main/binary-{architecture}/Packages.gz"
    release_text = read_url(f"{suite_path}/Release").decode("utf-8", "replace")
    release_hashes = parse_release_sha256(release_text)
    if package_index_name not in release_hashes:
        raise ValueError(f"Termux Release file has no hash for {package_index_name}")

    index_data = read_url(f"{suite_path}/{package_index_name}")
    expected_hash, expected_size = release_hashes[package_index_name]
    if len(index_data) != expected_size or sha256_bytes(index_data) != expected_hash:
        raise ValueError(f"Termux package index verification failed for {architecture}")
    package_records = parse_package_index(
        gzip.decompress(index_data).decode("utf-8", "replace")
    )

    architecture_root = output_root / architecture
    package_directory = architecture_root / "debs"
    rootfs_directory = architecture_root / "rootfs"
    if rootfs_directory.exists() and any(rootfs_directory.iterdir()):
        raise FileExistsError(
            f"refusing to overlay an existing extracted Termux root: {rootfs_directory}"
        )
    rootfs_directory.mkdir(parents=True, exist_ok=True)

    for package_name in TOOLCHAIN_PACKAGES:
        record = select_package_record(package_records, package_name, architecture)
        package_file = package_directory / Path(record["Filename"]).name
        download_verified_package(repository, record, package_file)
        subprocess.run(["dpkg-deb", "-x", str(package_file), str(rootfs_directory)], check=True)
        print(
            f"{architecture}: staged {package_name} {record['Version']} "
            f"({record['Architecture']})"
        )

    abi_manifest = architecture_root / "abi.txt"
    abi_manifest.write_text(
        f"termux_arch={architecture}\nandroid_abi={TERMUX_ARCHITECTURES[architecture]}\n",
        encoding="ascii",
    )


def main():
    args = parse_arguments()
    architectures = [item.strip() for item in args.architectures.split(",") if item.strip()]
    if not architectures:
        raise ValueError("at least one Termux architecture must be selected")
    invalid = sorted(set(architectures) - set(TERMUX_ARCHITECTURES))
    if invalid:
        raise ValueError("unsupported Termux architectures: " + ", ".join(invalid))
    if len(set(architectures)) != len(architectures):
        raise ValueError("Termux architectures must not be repeated")

    args.output_root.mkdir(parents=True, exist_ok=True)
    for architecture in architectures:
        stage_architecture(args.repository, args.output_root, architecture)

    print(f"Staged Termux toolchain packages under {args.output_root}")


if __name__ == "__main__":
    main()


# end of stage-android-selfhost-toolchain.py
