#!/usr/bin/env python3
#
# Project: FreeBASIC Tiko Editor package matrix
# ---------------------------------------------
#
# File: build-linux-matrix.py
#
# Purpose:
#
#     Build and qualify a Tiko Linux package in each FreeBASIC Linux package
#     target's native container image.
#
# Responsibilities:
#
#     * read the configured Linux package rows from the FreeBASIC matrix
#     * run one disposable, architecture-matched Docker container per row
#     * persist package logs and success markers for restartable matrix work
#
# This file intentionally does NOT define package contents or F5 test logic.
#

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional


ROOT = Path(__file__).resolve().parents[2]
MATRIX_SCRIPT = ROOT / "build_scripts" / "linux-cross-build-freebasic-matrix.sh"
DEFAULT_TIKO_ROOT = Path.home() / "fb_corpus" / "tiko-editor"
SUCCESS_DIR = ROOT / "out" / "tiko" / "logs" / "linux-success"
LOG_DIR = ROOT / "out" / "tiko" / "logs" / "linux"

DOCKER_PLATFORMS = {
	"amd64": "linux/amd64",
	"x86_64": "linux/amd64",
	"i386": "linux/386",
	"i586": "linux/386",
	"arm64": "linux/arm64",
	"aarch64": "linux/arm64",
	"armhf": "linux/arm/v7",
	"armv7": "linux/arm/v7",
	"armv7h": "linux/arm/v7",
	"armv7l": "linux/arm/v7",
	"armel": "linux/arm/v5",
	"ppc64el": "linux/ppc64le",
	"ppc64le": "linux/ppc64le",
	"s390x": "linux/s390x",
	"riscv64": "linux/riscv64",
	"loong64": "linux/loong64",
}


@dataclass(frozen=True)
class Row:
	family: str
	distro: str
	release: str
	arch: str
	image: str
	output_dir: Path

	@property
	def key(self) -> str:
		return f"{self.family}__{self.distro}__{self.release}__{self.arch}"

	@property
	def target(self) -> str:
		return f"{self.family}:{self.distro}:{self.release}:{self.arch}"


def parse_args() -> argparse.Namespace:
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("--tiko-root", type=Path, default=DEFAULT_TIKO_ROOT)
	parser.add_argument("--target", action="append", default=[], help="matrix target id; repeatable")
	parser.add_argument("--family", action="append", default=[], help="limit to a package family")
	parser.add_argument("--limit", type=int, help="process at most this many rows")
	parser.add_argument("--force", action="store_true", help="rebuild rows with success markers")
	parser.add_argument("--list", action="store_true", help="list Linux targets and exit")
	return parser.parse_args()


def load_rows() -> list[Row]:
	result = subprocess.run(
		[MATRIX_SCRIPT, "--list"], check=True, text=True, stdout=subprocess.PIPE
	)
	rows: list[Row] = []
	for line in result.stdout.splitlines():
		fields = line.split("|")
		if len(fields) != 7:
			raise SystemExit(f"unexpected FreeBASIC matrix row: {line}")
		family, distro, release, arch, image, _builder, output_dir = fields
		if family == "vm":
			continue
		path = Path(output_dir)
		if not path.is_absolute():
			path = ROOT / path
		rows.append(Row(family, distro, release, arch, image, path))
	return rows


def package_name(row: Row) -> str:
	return f"Tiko-Editor-1.3.2-linux-{row.distro}-{row.release}-{row.arch}.tar.xz"


def package_inputs_exist(row: Row) -> bool:
	patterns = {
		"deb": (f"freebasic_*_{row.arch}.deb", "freebasic-bindings_*_all.deb", "freebasic-runtime_*_all.deb"),
		"apk": ("freebasic-*.apk",),
		"rpm": ("freebasic-1.20.6-1.*.rpm",),
		"archlinux": ("freebasic-1.20.6-1-*.pkg.tar.*",),
		"slackware": ("freebasic-*-1.txz",),
	}
	return all(any(row.output_dir.glob(pattern)) for pattern in patterns[row.family])


def package_cache_mount(row: Row) -> Optional[tuple[str, str]]:
	if row.family == "deb":
		return "cache/apt/archives", "/var/cache/apt/archives"
	if row.family == "apk":
		return "cache/apk", "/var/cache/apk"
	if row.family == "rpm":
		if row.distro == "opensuse":
			return "cache/zypp", "/var/cache/zypp"
		return "cache/dnf", "/var/cache/dnf"
	if row.family == "archlinux":
		return "cache/pacman", "/var/cache/pacman/pkg"
	if row.family == "slackware":
		return "cache/slackware", "/var/cache/packages"
	return None


def run_row(row: Row, tiko_root: Path, force: bool) -> bool:
	if row.arch not in DOCKER_PLATFORMS:
		print(f"FAIL {row.target}: no Docker platform mapping for {row.arch}")
		return False
	if not row.output_dir.is_dir():
		print(f"FAIL {row.target}: FreeBASIC package directory is missing: {row.output_dir}")
		return False
	if not package_inputs_exist(row):
		print(f"FAIL {row.target}: required local FreeBASIC install package(s) are missing")
		return False
	
	SUCCESS_DIR.mkdir(parents=True, exist_ok=True)
	LOG_DIR.mkdir(parents=True, exist_ok=True)
	package_dir = ROOT / "out" / "tiko" / "packages" / "linux" / row.distro / row.release / row.arch
	package_dir.mkdir(parents=True, exist_ok=True)
	cache_mount = package_cache_mount(row)
	cache_dir = ROOT / "out" / "tiko" / cache_mount[0] if cache_mount else None
	if cache_dir is not None:
		cache_dir.mkdir(parents=True, exist_ok=True)
	marker = SUCCESS_DIR / f"{row.key}.json"
	log_path = LOG_DIR / f"{row.key}.log"
	if marker.exists() and not force:
		print(f"SKIP {row.target}: success marker exists")
		return True

	container_name = f"tiko-{row.key}"
	platform = DOCKER_PLATFORMS[row.arch]
	command = [
		"docker", "run", "--rm", "--platform", platform,
		"--name", container_name,
		"--label", "org.freebasic.tiko.matrix=1",
		"--volume", f"{ROOT}:/repo:ro",
		"--volume", f"{tiko_root}:/tiko:ro",
		"--volume", f"{package_dir}:/out",
		"--env", f"FBC_FAMILY={row.family}",
		"--env", f"FBC_DISTRO={row.distro}",
		"--env", f"FBC_RELEASE={row.release}",
		"--env", f"FBC_ARCH={row.arch}",
		"--env", f"FBC_PACKAGE_DIR=/repo/{row.output_dir.relative_to(ROOT)}",
		"--env", f"TIKO_TARGET_LABEL={row.target}",
		"--env", f"TIKO_TEST_WAIT_SECONDS={os.environ.get('TIKO_TEST_WAIT_SECONDS', '300')}",
	]
	if cache_mount and cache_dir is not None:
		command.extend(["--volume", f"{cache_dir}:{cache_mount[1]}"])
	command.extend([
		row.image,
		"bash", "/repo/build_scripts/tiko-patches/linux-container-entry.sh",
	])

	print(f"START {row.target} ({platform}, {row.image})", flush=True)
	start = time.monotonic()
	last_report = start
	with log_path.open("w", encoding="utf-8") as log_file:
		process = subprocess.Popen(command, stdout=log_file, stderr=subprocess.STDOUT)
		try:
			while process.poll() is None:
				time.sleep(15)
				elapsed = time.monotonic() - start
				if elapsed - (last_report - start) >= 60:
					last_report = time.monotonic()
					try:
						last_line = log_path.read_text(errors="replace").splitlines()[-1]
					except (OSError, IndexError):
						last_line = "waiting for container output"
					print(f"RUNNING {row.target} {int(elapsed)}s: {last_line[:140]}", flush=True)
			status = process.returncode
		except KeyboardInterrupt:
			process.send_signal(signal.SIGINT)
			try:
				status = process.wait(timeout=30)
			except subprocess.TimeoutExpired:
				process.terminate()
				status = process.wait()
				
	if status != 0:
		print(f"FAIL {row.target}: exit {status}; log {log_path}")
		try:
			lines = log_path.read_text(errors="replace").splitlines()
			print("\n".join(lines[-25:]))
		except OSError:
			pass
		return False

	archive = package_dir / package_name(row)
	checksum = archive.with_suffix(archive.suffix + ".sha256")
	if not archive.is_file() or not checksum.is_file():
		print(f"FAIL {row.target}: package archive or checksum was not produced")
		return False
	marker.write_text(
		json.dumps(
			{
				"target": row.target,
				"image": row.image,
				"platform": platform,
				"archive": str(archive.relative_to(ROOT)),
				"sha256": checksum.read_text(encoding="ascii").split()[0],
				"completed_utc": datetime.now(timezone.utc).isoformat(),
			},
			indent=2,
		)
		+ "\n",
		encoding="utf-8",
	)
	print(f"PASS {row.target}: {archive.relative_to(ROOT)} ({int(time.monotonic() - start)}s)")
	return True


def main() -> int:
	args = parse_args()
	tiko_root = args.tiko_root.resolve()
	if not tiko_root.is_dir() or not (tiko_root / "src" / "tiko.bas").is_file():
		raise SystemExit(f"local Tiko repo not found: {tiko_root}")
	rows = load_rows()
	if args.family:
		rows = [row for row in rows if row.family in args.family]
	if args.target:
		wanted = set(args.target)
		rows = [row for row in rows if row.target in wanted]
		missing = wanted - {row.target for row in rows}
		if missing:
			raise SystemExit(f"unknown matrix target(s): {', '.join(sorted(missing))}")
	if args.limit is not None:
		if args.limit < 1:
			raise SystemExit("--limit must be positive")
		rows = rows[:args.limit]
	if args.list:
		for row in rows:
			print(f"{row.target}|{row.image}|{DOCKER_PLATFORMS.get(row.arch, 'UNMAPPED')}")
		return 0

	failures = 0
	for row in rows:
		if not run_row(row, tiko_root, args.force):
			failures += 1
	if failures:
		print(f"LINUX TIKO MATRIX FAILED: {failures} target(s)")
		return 1
	print(f"LINUX TIKO MATRIX PASSED: {len(rows)} target(s)")
	return 0


if __name__ == "__main__":
	sys.exit(main())

# end of build-linux-matrix.py
