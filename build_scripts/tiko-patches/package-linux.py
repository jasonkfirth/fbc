#!/usr/bin/env python3
# Project: FreeBASIC Tiko Editor package tools
# File: package-linux.py
# Purpose: Create a Linux archive package from a locally built Tiko tree.
# Responsibilities: validate staged app files, add install instructions, and
# write a target-labelled, checksummed tar.xz package.
# This file intentionally does not compile Tiko or install system libraries.
"""Package a locally built Tiko Editor tree for Linux."""

import argparse
import hashlib
import re
import shutil
import tarfile
import tempfile
from pathlib import Path
from typing import Optional


def parse_args() -> argparse.Namespace:
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("--source-root", required=True, type=Path)
	parser.add_argument("--output-dir", required=True, type=Path)
	parser.add_argument(
		"--os", choices=("auto", "linux", "freebsd", "netbsd", "openbsd", "dragonfly",
			"solaris", "illumos"), default="auto",
		help="target OS; auto treats BSD and illumos distro names as OS names",
	)
	parser.add_argument("--distro", required=True)
	parser.add_argument("--release", required=True)
	parser.add_argument("--arch", required=True)
	parser.add_argument("--version", type=str)
	return parser.parse_args()


def editor_version(source_root: Path, requested: Optional[str]) -> str:
	if requested is not None:
		version = requested
	else:
		main_source = (source_root / "src" / "tiko.bas").read_text(encoding="utf-8")
		match = re.search(r'^Const TIKO_NATIVE_VERSION As String = "([0-9.]+)"', main_source, re.M)
		if match is None:
			raise SystemExit("could not read Tiko's version from src/tiko.bas")
		version = match.group(1)
	if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) is None:
		raise SystemExit(f"invalid Tiko version: {version}")
	return version


def copy_required(source_root: Path, package_root: Path) -> None:
	required = (
		"bin/tiko",
		"bin/assets",
		"bin/LICENSES",
		"settings",
		"tiko_native.ini",
		"changes.txt",
		"LICENSE",
		"README.md",
	)
	for relative_name in required:
		path = source_root / relative_name
		if not path.exists():
			raise SystemExit(f"required Tiko package input is missing: {path}")

	for relative_name in required:
		source = source_root / relative_name
		destination = package_root / relative_name
		destination.parent.mkdir(parents=True, exist_ok=True)
		if source.is_dir():
			shutil.copytree(source, destination, symlinks=True, ignore=shutil.ignore_patterns("*.exe"))
		else:
			shutil.copy2(source, destination)


def write_install_files(
	package_root: Path, os_name: str, distro: str, release: str, arch: str,
	version: str,
) -> None:
	target_label = (
		f"{distro} {release} {arch}" if os_name == "linux"
		else f"{os_name} {release} {arch}"
	)
	(package_root / "PACKAGE.txt").write_text(
		f"Tiko Editor {version}\nUnix package target: {target_label}\n"
		"Install FreeBASIC separately to use F5 compiler integration.\n",
		encoding="utf-8",
	)
	(package_root / "install.sh").write_text(
		"#!/bin/sh\n"
		"set -eu\n"
		"prefix=${1:-/opt/tiko-editor}\n"
		"bindir=${BINDIR:-/usr/local/bin}\n"
		"package_dir=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd) || exit 1\n"
		"mkdir -p \"$prefix\" \"$bindir\"\n"
		"cp -a \"$package_dir/.\" \"$prefix/\"\n"
		"ln -sfn \"$prefix/bin/tiko\" \"$bindir/tiko-editor\"\n"
		"printf 'Installed Tiko Editor under %s\\n' \"$prefix\"\n",
		encoding="utf-8",
	)
	(package_root / "install.sh").chmod(0o755)
	(package_root / "INSTALL.txt").write_text(
		"Install with ./install.sh [PREFIX]. The default prefix is /opt/tiko-editor.\n"
		"The installer creates a tiko-editor command in /usr/local/bin.\n"
		"F5 uses the FreeBASIC compiler installed on the system.\n",
		encoding="utf-8",
	)


def main() -> None:
	args = parse_args()
	source_root = args.source_root.resolve()
	output_dir = args.output_dir.resolve()
	version = editor_version(source_root, args.version)
	for value in (args.distro, args.release, args.arch):
		if re.fullmatch(r"[A-Za-z0-9._+-]+", value) is None:
			raise SystemExit(f"invalid package target component: {value}")
	os_name = args.os
	if os_name == "auto":
		if args.distro in (
			"freebsd", "netbsd", "openbsd", "dragonfly", "solaris", "illumos"
		):
			os_name = args.distro
		else:
			os_name = "linux"

	output_dir.mkdir(parents=True, exist_ok=True)
	if os_name == "linux":
		package_name = f"Tiko-Editor-{version}-linux-{args.distro}-{args.release}-{args.arch}"
	else:
		package_name = f"Tiko-Editor-{version}-{os_name}-{args.release}-{args.arch}"
	archive_path = output_dir / f"{package_name}.tar.xz"
	with tempfile.TemporaryDirectory(prefix="tiko-linux-package-", dir=output_dir) as temporary:
		stage = Path(temporary) / package_name
		copy_required(source_root, stage)
		write_install_files(stage, os_name, args.distro, args.release, args.arch, version)
		with tarfile.open(archive_path, "w:xz", preset=6) as archive:
			archive.add(stage, arcname=package_name, recursive=True)

	digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
	(archive_path.with_suffix(archive_path.suffix + ".sha256")).write_text(
		f"{digest}  {archive_path.name}\n", encoding="ascii"
	)
	print(f"Created {archive_path}")


if __name__ == "__main__":
	main()

# end of package-linux.py
