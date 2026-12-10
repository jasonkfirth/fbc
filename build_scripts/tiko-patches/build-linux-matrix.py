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
import hashlib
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
HOST_CLANG = Path("/usr/lib/llvm-21/bin/clang")
HOST_SYSTEM_RUNTIME = [
	("/usr/lib/x86_64-linux-gnu", "/host/usr/lib/x86_64-linux-gnu"),
	("/lib/x86_64-linux-gnu", "/host/lib/x86_64-linux-gnu"),
	("/lib64/ld-linux-x86-64.so.2", "/host/lib64/ld-linux-x86-64.so.2"),
]
HOST_CLANG_RUNTIME = ("/usr/lib/llvm-21", "/host/usr/lib/llvm-21")
HOST_X11_RUNTIME = [
	("/usr/bin/xdotool", "/host/usr/bin/xdotool"),
	("/usr/bin/xterm", "/host/usr/bin/xterm"),
]
IMAGE_OVERRIDES = {
	("deb", "debian", "sid", "loong64"): "ghcr.io/loong64/debian:forky",
	("deb", "debian", "trixie", "armhf"): "arm32v7/debian:trixie",
	("deb", "debian", "sid", "armhf"): "arm32v7/debian:sid",
	("deb", "ubuntu", "resolute", "arm64"): "arm64v8/ubuntu:26.04",
	("archlinux", "archlinux", "current", "aarch64"): "menci/archlinuxarm:base",
	("archlinux", "archlinux", "current", "riscv64"): "onemoreyetone/archriscv:latest",
	("rpm", "fedora", "rawhide", "ppc64le"): "registry.fedoraproject.org/fedora:rawhide",
}

BINARY_BASELINES = {
	("musl", "x86_64"): "apk:alpine:3.24:x86_64",
	("musl", "aarch64"): "apk:alpine:3.24:aarch64",
	("musl", "armv7"): "apk:alpine:3.24:armv7",
	("musl", "ppc64le"): "apk:alpine:3.24:ppc64le",
	("musl", "s390x"): "apk:alpine:3.24:s390x",
	("musl", "riscv64"): "apk:alpine:3.24:riscv64",
	("glibc", "x86_64"): "rpm:rocky:10:x86_64",
	("glibc", "aarch64"): "rpm:almalinux:10:aarch64",
	("glibc", "ppc64le"): "rpm:almalinux:10:ppc64le",
	("glibc", "s390x"): "rpm:almalinux:10:s390x",
	("glibc", "riscv64"): "rpm:rocky:10:riscv64",
	("glibc", "armhf"): "deb:debian:trixie:armhf",
	("glibc", "armel"): "deb:debian:trixie:armel",
	("glibc", "loong64"): "deb:debian:sid:loong64",
	("glibc", "armv7h"): "archlinux:archlinux:current:armv7h",
	("slackware15", "x86_64"): "slackware:slackware:15.0:x86_64",
	("slackware15", "i586"): "slackware:slackware:15.0:i586",
	("slackware15", "armv7l"): "slackware:slackware:15.0:armv7l",
}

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
	parser.add_argument(
		"--package-root", type=Path, default=ROOT / "out" / "packages" / "linux",
		help="destination for release archives; defaults to out/packages/linux",
	)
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
		image = IMAGE_OVERRIDES.get((family, distro, release, arch), image)
		path = Path(output_dir)
		if not path.is_absolute():
			path = ROOT / path
		rows.append(Row(family, distro, release, arch, image, path))
	return rows


def package_pattern(row: Row) -> str:
	patterns = {
		"deb": "tiko-editor_*.deb",
		"apk": "tiko-editor-*.apk",
		"rpm": "tiko-editor-*.rpm",
		"archlinux": "tiko-editor-*.pkg.tar.*",
		"slackware": "tiko-editor-*.txz",
	}
	return patterns[row.family]


def find_package(row: Row, package_dir: Path) -> Path | None:
	packages = sorted(
		path for path in package_dir.glob(package_pattern(row))
		if path.is_file() and not path.name.endswith(".sha256")
	)
	return packages[0] if len(packages) == 1 else None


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
			return f"cache/zypp/{row.arch}", "/var/cache/zypp"
		return f"cache/dnf/{row.arch}", "/var/cache/dnf"
	if row.family == "archlinux":
		return f"cache/pacman/{row.arch}", "/var/cache/pacman/pkg"
	if row.family == "slackware":
		return "cache/slackware", "/var/cache/packages"
	return None


def binary_cache_identity(row: Row) -> tuple[str, str]:
	architecture = {
		"amd64": "x86_64",
		"arm64": "aarch64",
		"ppc64el": "ppc64le",
	}.get(row.arch, row.arch)
	if row.family == "apk":
		return "musl", architecture
	if row.family == "slackware" and row.arch in ("x86_64", "i586", "armv7l"):
		return "slackware15", architecture
	return "glibc", architecture


def binary_cache_baseline(row: Row) -> bool:
	identity = binary_cache_identity(row)
	return BINARY_BASELINES.get(identity) == row.target


def valid_cached_binary(binary_path: Path) -> bool:
	checksum_path = binary_path.with_name(binary_path.name + ".sha256")
	try:
		expected_checksum = checksum_path.read_text(encoding="ascii").split()[0]
		checksum = hashlib.sha256()
		with binary_path.open("rb") as binary_file:
			for block in iter(lambda: binary_file.read(1024 * 1024), b""):
				checksum.update(block)
		return checksum.hexdigest() == expected_checksum
	except (OSError, IndexError, UnicodeError):
		return False


def local_image_matches_platform(image: str, platform: str) -> bool:
	result = subprocess.run(
		[
			"docker", "image", "inspect", "--format",
			"{{.Os}}/{{.Architecture}}{{if .Variant}}/{{.Variant}}{{end}}",
			image,
		],
		check=False,
		text=True,
		stdout=subprocess.PIPE,
		stderr=subprocess.DEVNULL,
	)
	if result.returncode != 0:
		return False

	local_platform = result.stdout.strip()
	if local_platform == platform:
		return True

	# Docker may omit ARM64's default v8 variant even when the image matches.
	return platform == "linux/arm64" and local_platform == "linux/arm64/v8"


def tiko_source_sha256(tiko_root: Path) -> str:
	checksum = hashlib.sha256()
	excluded_root_directories = {
		".git", "bin", "screenshots", "tests", "toolchains", "tools"
	}
	for current_root, directories, filenames in os.walk(tiko_root):
		current_path = Path(current_root)
		if current_path == tiko_root:
			directories[:] = sorted(
				name for name in directories if name not in excluded_root_directories
			)
		else:
			directories.sort()
		for filename in sorted(filenames):
			path = current_path / filename
			relative_path = path.relative_to(tiko_root).as_posix()
			checksum.update(relative_path.encode("utf-8"))
			checksum.update(b"\0")
			with path.open("rb") as source_file:
				for block in iter(lambda: source_file.read(1024 * 1024), b""):
					checksum.update(block)
			checksum.update(b"\0")
	return checksum.hexdigest()


def marker_matches_source(marker: Path, source_sha256: str) -> bool:
	try:
		marker_data = json.loads(marker.read_text(encoding="utf-8"))
		if marker_data.get("source_sha256") != source_sha256:
			return False
		archive = ROOT / marker_data["archive"]
		if not archive.is_file():
			return False
		return hashlib.sha256(archive.read_bytes()).hexdigest() == marker_data.get("sha256")
	except (OSError, KeyError, TypeError, ValueError):
		return False


def run_row(
	row: Row,
	tiko_root: Path,
	package_root: Path,
	binary_cache_root: Path,
	source_sha256: str,
	force: bool,
) -> bool:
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
	package_dir = package_root / row.distro / row.release / row.arch
	package_dir.mkdir(parents=True, exist_ok=True)
	cache_mount = package_cache_mount(row)
	cache_dir = ROOT / "out" / "tiko" / cache_mount[0] if cache_mount else None
	if cache_dir is not None:
		cache_dir.mkdir(parents=True, exist_ok=True)
	marker = SUCCESS_DIR / f"{row.key}.json"
	log_path = LOG_DIR / f"{row.key}.log"
	cache_abi, cache_arch = binary_cache_identity(row)
	cache_key = f"{cache_abi}-{cache_arch}"
	cache_path = binary_cache_root / cache_key
	cache_available = (
		cache_path.is_file()
		and cache_path.stat().st_size > 0
		and valid_cached_binary(cache_path)
	)
	cache_baseline = binary_cache_baseline(row)
	if (
		marker.exists()
		and not force
		and marker_matches_source(marker, source_sha256)
		and (not cache_baseline or cache_available)
	):
		print(f"SKIP {row.target}: success marker exists")
		return True

	container_name = f"tiko-{row.key}"
	platform = DOCKER_PLATFORMS[row.arch]
	existing_container = subprocess.run(
		["docker", "inspect", "--format", "{{.State.Status}}", container_name],
		check=False,
		text=True,
		stdout=subprocess.PIPE,
		stderr=subprocess.DEVNULL,
	)
	if existing_container.returncode == 0:
		container_status = existing_container.stdout.strip()
		if container_status in ("running", "restarting", "paused"):
			print(f"FAIL {row.target}: container {container_name} is already {container_status}")
			return False
		removed = subprocess.run(
			["docker", "rm", "--force", container_name],
			check=False,
			stdout=subprocess.DEVNULL,
			stderr=subprocess.PIPE,
			text=True,
		)
		if removed.returncode != 0:
			print(f"FAIL {row.target}: stale container could not be removed: {removed.stderr.strip()}")
			return False
	command = [
		"docker", "run", "--detach", "--platform", platform,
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
		"--env", f"TERM={os.environ.get('TERM', 'xterm')}",
	]
	if cache_mount and cache_dir is not None:
		command.extend(["--volume", f"{cache_dir}:{cache_mount[1]}"])
	if cache_available or cache_baseline:
		binary_cache_root.mkdir(parents=True, exist_ok=True)
		command.extend(["--volume", f"{binary_cache_root}:/tiko-binary-cache"])
		command.extend(["--env", f"TIKO_BINARY_CACHE_KEY={cache_key}"])
		command.extend([
			"--env",
			f"TIKO_BINARY_CACHE_WRITE={1 if cache_baseline and not cache_available else 0}",
		])
	use_host_clang = (
		os.uname().machine == "x86_64"
		and row.arch not in ("amd64", "x86_64")
		and HOST_CLANG.is_file()
		and all(Path(source).exists() for source, _destination in HOST_SYSTEM_RUNTIME)
		and Path(HOST_CLANG_RUNTIME[0]).is_dir()
	)
	use_host_x11 = (
		os.uname().machine == "x86_64"
		and (
			(row.family == "rpm" and row.distro in ("rocky", "almalinux") and row.release == "10")
			or row.family == "slackware"
		)
		and all(Path(source).exists() for source, _destination in HOST_SYSTEM_RUNTIME)
		and all(Path(source).exists() for source, _destination in HOST_X11_RUNTIME)
	)
	use_host_xdotool = (
		os.uname().machine == "x86_64"
		and row.family == "slackware"
		and row.arch in ("x86_64", "i586")
		and all(Path(source).exists() for source, _destination in HOST_SYSTEM_RUNTIME)
		and Path("/usr/bin/xdotool").is_file()
	)
	if use_host_clang or use_host_x11 or use_host_xdotool:
		for source, destination in HOST_SYSTEM_RUNTIME:
			command.extend(["--volume", f"{source}:{destination}:ro"])
	if use_host_clang:
		command.extend(["--volume", f"{HOST_CLANG_RUNTIME[0]}:{HOST_CLANG_RUNTIME[1]}:ro"])
		command.extend(["--env", "TIKO_HOST_CLANG_CROSS=1"])
	if use_host_x11:
		for source, destination in HOST_X11_RUNTIME:
			command.extend(["--volume", f"{source}:{destination}:ro"])
		display_number = 100 + (os.getpid() % 500)
		command.extend([
			"--volume", "/tmp/.X11-unix:/tmp/.X11-unix",
			"--env", f"TIKO_TEST_DISPLAY=:{display_number}",
			"--env", "TIKO_USE_EXTERNAL_X11_SERVER=1",
		])
		command.extend(["--env", "TIKO_HOST_X11_TOOLS=1"])
	if (use_host_x11 and row.arch in ("x86_64", "amd64")) or use_host_xdotool:
		command.extend(["--volume", "/usr/bin/xdotool:/host/usr/bin/xdotool:ro"])
		command.extend(["--env", "TIKO_HOST_XDOTOOL=1"])
	if row.family == "apk":
		command.extend([
			row.image,
			"sh", "-c",
			"apk add --no-cache bash && exec bash /repo/build_scripts/tiko-patches/linux-container-entry.sh",
		])
	else:
		command.extend([
			row.image,
			"bash", "/repo/build_scripts/tiko-patches/linux-container-entry.sh",
		])

	print(f"START {row.target} ({platform}, {row.image})", flush=True)
	start = time.monotonic()
	last_report = start
	host_xvfb = None
	host_xvfb_log = None
	try:
		with log_path.open("w", encoding="utf-8") as log_file:
			pulled = subprocess.run(
				["docker", "pull", "--platform", platform, row.image],
				check=False,
				stdout=log_file,
				stderr=subprocess.STDOUT,
			)
			if pulled.returncode != 0 and local_image_matches_platform(row.image, platform):
				log_file.write(
					f"Using local-only Docker image {row.image} for {platform}; "
					"its image metadata matches the requested platform.\n"
				)
			elif pulled.returncode != 0:
				print(
					f"FAIL {row.target}: could not pull {row.image} for {platform}; "
					f"log {log_path}"
				)
				return False
			if use_host_x11:
				display_number = 100 + (os.getpid() % 500)
				host_xvfb_log = (LOG_DIR / f"{row.key}.xvfb.log").open("w", encoding="utf-8")
				host_xvfb = subprocess.Popen(
					[
						"/usr/bin/Xvfb", f":{display_number}", "-screen", "0",
						"1280x800x24", "-nolisten", "tcp", "-ac",
						"-extension", "MIT-SHM",
					],
					stdout=host_xvfb_log,
					stderr=subprocess.STDOUT,
				)
				time.sleep(2)
				if host_xvfb.poll() is not None:
					print(f"FAIL {row.target}: host Xvfb exited; log {LOG_DIR / f'{row.key}.xvfb.log'}")
					return False
			created = subprocess.run(command, check=False, text=True, capture_output=True)
			if created.returncode != 0:
				log_file.write(created.stdout)
				log_file.write(created.stderr)
				print(
					f"FAIL {row.target}: docker run exited with {created.returncode}; "
					f"log {log_path}"
				)
				return False
			wait_process = subprocess.Popen(
				["docker", "wait", container_name],
				stdout=subprocess.PIPE,
				stderr=subprocess.PIPE,
				text=True,
			)
			log_process = subprocess.Popen(
				["docker", "logs", "--follow", container_name],
				stdout=log_file,
				stderr=subprocess.STDOUT,
			)
			try:
				while wait_process.poll() is None:
					time.sleep(15)
					elapsed = time.monotonic() - start
					if elapsed - (last_report - start) >= 60:
						last_report = time.monotonic()
						try:
							last_line = log_path.read_text(errors="replace").splitlines()[-1]
						except (OSError, IndexError):
							last_line = "waiting for container output"
						print(f"RUNNING {row.target} {int(elapsed)}s: {last_line[:140]}", flush=True)
				wait_stdout, wait_stderr = wait_process.communicate()
				if wait_process.returncode != 0:
					log_file.write(wait_stderr)
					status = wait_process.returncode
				else:
					try:
						status = int(wait_stdout.strip())
					except ValueError:
						log_file.write(f"Unexpected docker wait output: {wait_stdout!r}\\n")
						status = 1
				log_process.wait(timeout=30)
			except KeyboardInterrupt:
					subprocess.run(["docker", "stop", "--time", "10", container_name], check=False)
					wait_process.wait()
					log_process.wait(timeout=30)
					status = 130
			finally:
				subprocess.run(["docker", "rm", "--force", container_name], check=False,
					stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
	finally:
		if host_xvfb is not None and host_xvfb.poll() is None:
			host_xvfb.terminate()
			try:
				host_xvfb.wait(timeout=10)
			except subprocess.TimeoutExpired:
				host_xvfb.kill()
				host_xvfb.wait()
		if host_xvfb_log is not None:
			host_xvfb_log.close()
	if status != 0:
		print(f"FAIL {row.target}: exit {status}; log {log_path}")
		try:
			lines = log_path.read_text(errors="replace").splitlines()
			print("\n".join(lines[-25:]))
		except OSError:
			pass
		return False

	archive = find_package(row, package_dir)
	if archive is None:
		print(f"FAIL {row.target}: native Tiko package was not produced")
		return False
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
				"source_sha256": source_sha256,
				"completed_utc": datetime.now(timezone.utc).isoformat(),
			},
			indent=2,
		)
		+ "\n",
		encoding="utf-8",
	)
	print(f"PASS {row.target}: {archive.relative_to(ROOT)} ({int(time.monotonic() - start)}s)")
	return True


def write_package_manifest(package_root: Path) -> None:
	package_suffixes = (
		".deb",
		".apk",
		".rpm",
		".pkg.tar.zst",
		".pkg.tar.xz",
		".pkg.tar.gz",
		".pkg.tar.bz2",
		".txz",
	)
	archives = sorted(
		path for path in package_root.rglob("tiko-editor_*")
		if path.is_file() and path.name.endswith(package_suffixes)
	)
	archives.extend(sorted(
		path for path in package_root.rglob("tiko-editor-*")
		if path.is_file() and path.name.endswith(package_suffixes)
	))
	archives = sorted(set(archives))
	lines = []
	for archive in archives:
		digest = hashlib.sha256(archive.read_bytes()).hexdigest()
		relative_path = archive.relative_to(package_root)
		lines.append(f"{digest}  {relative_path.as_posix()}\n")
	package_root.mkdir(parents=True, exist_ok=True)
	(package_root / "SHA256SUMS").write_text("".join(lines), encoding="ascii")


def main() -> int:
	args = parse_args()
	tiko_root = args.tiko_root.resolve()
	source_sha256 = tiko_source_sha256(tiko_root)
	package_root = args.package_root.resolve()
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
	rows.sort(
		key=lambda row: (
			binary_cache_identity(row),
			0 if binary_cache_baseline(row) else 1,
			row.target,
		)
	)

	failures = 0
	binary_cache_root = ROOT / "out" / "tiko" / "cache" / "linux-binaries" / source_sha256
	for row in rows:
		if not run_row(
			row,
			tiko_root,
			package_root,
			binary_cache_root,
			source_sha256,
			args.force,
		):
			failures += 1
	write_package_manifest(package_root)
	if failures:
		print(f"LINUX TIKO MATRIX FAILED: {failures} target(s)")
		return 1
	print(f"LINUX TIKO MATRIX PASSED: {len(rows)} target(s)")
	return 0


if __name__ == "__main__":
	sys.exit(main())

# end of build-linux-matrix.py
