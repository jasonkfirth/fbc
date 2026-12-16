#!/usr/bin/env python3
"""
Project: FreeBASIC Android tests
File: android-api9-tests.py

Build ARMv7 test executables and run them on a Gingerbread emulator.
Reuse the unit makefile for source selection and Exampleageddon for its
classification, fixtures and reports. GUI and sound checks belong in APKs.
"""

import concurrent.futures
import fcntl
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests"
OUT = ROOT / "out/android-api9"
LIB = Path(os.environ["FBANDROID_LIBDIR"])
CC = os.environ["FBANDROID_API9_CC"]
ADB = Path(os.environ["ANDROID_HOME"]) / "platform-tools/adb"
SERIAL = os.getenv("ANDROID_SERIAL", "emulator-5554")
JOBS = int(os.getenv("JOBS", "3"))


def compile_module(source, obj, flags):
    obj.parent.mkdir(parents=True, exist_ok=True)
    generated = obj.with_suffix(".c")
    subprocess.run([
        os.environ["FBANDROID_COMPILER"], "-prefix", ROOT,
        "-target", "armv7a-linux-androideabi", "-arch", "armv7a",
        "-gen", "gcc", "-r", "-pic", "-mt", "-i", ROOT / "inc",
        "-p", LIB, *flags, "-o", generated, source,
    ], check=True)
    subprocess.run([CC, "-O2", "-fno-strict-aliasing", "-fPIC", "-D__FB_ANDROID__",
                    "-c", generated, "-o", obj], check=True)


def link(objects, output):
    # Gingerbread predates Android's PIE loader. The APK path continues
    # to use a shared library loaded by NativeActivity.
    archives = [LIB / f"lib{name}mtpic.a" for name in ("fb", "fbrt", "fbgfx", "sfx")]
    subprocess.run([
        CC, "-no-pie", "-o", output, LIB / "fbrt0pic.o", *objects,
        "-Wl,--start-group", *archives, "-Wl,--end-group",
        "-llog", "-landroid", "-lEGL", "-lGLESv2", "-lOpenSLES", "-ldl", "-lm",
    ], check=True)


def adb(*args, timeout=15):
    return subprocess.check_output([ADB, "-s", SERIAL, *args], timeout=timeout)


def check_device():
    if not re.fullmatch(r"emulator-[0-9]+", SERIAL):
        sys.exit("Set ANDROID_SERIAL to the Gingerbread emulator.")
    api = adb("shell", "-n", "getprop ro.build.version.sdk").strip()
    if api not in (b"9", b"10"):
        sys.exit(f"Expected Android API 9 or 10 on {SERIAL}, found {api!r}")


def run_guest(binary, fixtures, arguments, report=None):
    # Old adbd may inherit a concurrent push's writable file descriptor
    # across fork, causing ETXTBSY. Serialize transfers and guest execution
    # while allowing independent compiler jobs to continue.
    with (OUT / "device.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        guest = "/data/local/tmp/fbc-" + uuid.uuid4().hex
        adb("shell", "-n", "mkdir " + guest)
        try:
            adb("push", str(fixtures) + "/.", guest + "/", timeout=60)
            adb("push", binary, guest + "/program", timeout=60)
            # Legacy adb shell does not forward the process exit status.
            # Only accept a trailing marker, even if the program is silent.
            command = (f"cd {guest} && chmod 755 program && "
                       "export FB_GFX_DRIVER=none SFXLIB_DRIVER=null && "
                       "./program " + shlex.join(arguments) +
                       " </dev/null; echo FB_ANDROID_STATUS=$?")
            for attempt in range(3):
                data = adb("shell", "-n", command, timeout=180 if report else 12)
                if not data.startswith(b"./program: text busy"):
                    break
                time.sleep(0.2)
            marker = re.search(rb"FB_ANDROID_STATUS=(\d+)\s*\Z", data)
            if not marker:
                sys.stdout.buffer.write(data)
                sys.exit("No guest exit status")
            sys.stdout.buffer.write(data[:marker.start()])
            if report:
                adb("pull", guest + "/results.xml", report)
            return int(marker[1])
        finally:
            # Only the unique directory allocated for this invocation.
            adb("shell", "-n", "rm -r " + guest)


def unit_tests():
    os.chdir(TESTS)
    # Use a private include so running this does not replace the host suite's
    # source list or reuse objects compiled for another processor.
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        selection = subprocess.check_output([
            "make", "-s", "-f", "unit-tests.mk", "TARGET=android-arm",
            "TESTS_TARGET_OS=android", f"UNIT_TESTS_INC={work}/sources.inc",
            '--eval=android_sources: ; @printf "%s\\n" $(SRCLIST)', "android_sources",
        ], text=True)
        sources = [Path(line) for line in selection.splitlines() if line.startswith("./")]
        if Path("fbc-tests.bas") not in sources:
            sys.exit("Missing fbc-tests.bas in makefile selection")
        sources.extend(sorted(Path("fbcunit/src").glob("*.bas")))

        def build(source):
            obj = OUT / "obj" / source.with_suffix(".o")
            compile_module(source, obj, ["-m", "fbc-tests", "-i", "fbcunit/inc"])
            return obj

        with concurrent.futures.ThreadPoolExecutor(JOBS) as workers:
            objects = list(workers.map(build, sources))
        binary = OUT / "fbc-tests"
        link(objects, binary)
        fixtures = Path(work) / "fixtures"
        shutil.copytree("data", fixtures / "data", ignore=shutil.ignore_patterns("*.o"))
        for directory in {p.parent for p in sources if p.parent != Path(".")}:
            for source in directory.iterdir():
                if source.suffix in (".bas", ".txt", ".csv", ".bin", ".dat"):
                    (fixtures / directory).mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, fixtures / source)
        return run_guest(binary, fixtures, ["--brief-summary", "--hide-cases",
                                            "--xml", "results.xml"], OUT / "results.xml")


def compile_example(args):
    # Exampleageddon supplies an isolated working directory per source.
    # Preserve compiler flags and pass every BASIC module to the linker.
    if "-lib" in args or "-dll" in args:
        sys.exit("This runner builds executables only")
    index = args.index("-x")
    binary = args[index + 1]
    del args[index:index + 2]
    sources = [Path(arg) for arg in args if arg.lower().endswith(".bas")]
    if not sources:
        sys.exit("No BASIC source specified")
    objects = [Path(arg) for arg in args if arg.endswith(".o")]
    flags = [arg for arg in args if not arg.lower().endswith((".bas", ".o"))]
    if "-m" not in flags:
        flags.extend(["-m", sources[0].stem])
    with tempfile.TemporaryDirectory() as work:
        for i, source in enumerate(sources):
            obj = Path(work) / f"module{i}.o"
            compile_module(source, obj, flags)
            objects.append(obj)
        link(objects, binary)
    return 0


def main(mode, *args):
    OUT.mkdir(parents=True, exist_ok=True)
    if mode == "compile":
        return compile_example(list(args))
    check_device()
    if mode == "run":
        return run_guest(args[0], Path.cwd(), args[1:])
    if mode in ("filenames", "resolver"):
        # These fixtures intentionally include names that differ only by
        # case. Create them inside the guest, even on case-folding hosts.
        if mode == "filenames":
            sources = ["android/legacy-filenames.bas"]
        else:
            sources = ["android/resolver.bas", "crt/socket.bas"]
        for relative in sources:
            source = TESTS / relative
            obj = OUT / (source.stem + ".o")
            binary = OUT / source.stem
            compile_module(source, obj, ["-m", source.stem])
            link([obj], binary)
            with tempfile.TemporaryDirectory(dir=OUT) as fixtures:
                status = run_guest(binary, Path(fixtures), [])
            if status:
                print(f"{source.name} failed with status {status}", file=sys.stderr)
                return status
        return 0
    if mode == "fbctests":
        return unit_tests()
    if mode == "examples":
        runner = str(Path(__file__).resolve())
        return subprocess.call([
            sys.executable, ROOT / "build_scripts/exampleageddon-freebasic.py",
            "--target-os", "android", "--outdir", OUT / "examples", "--no-prefix",
            "--jobs", str(JOBS), "--fbc", shlex.join([runner, "compile"]),
            "--fbc-arg=-gen", "--fbc-arg=gcc", "--run-prefix", runner,
            "--run-prefix", "run", "--run-timeout", "60", *args,
        ])
    sys.exit("Use android-api9.sh filenames, resolver, fbctests or examples")


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))

# end of android-api9-tests.py
