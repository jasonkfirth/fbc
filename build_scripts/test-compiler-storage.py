#!/usr/bin/env python3
"""FreeBASIC compiler storage regression runner.

File: test-compiler-storage.py
Purpose: Exercise the real allocation, container, and compiler buffer modules.
Responsibilities: Build native backend variants and check valid and rejected inputs.
This file intentionally does NOT test language-level string representations.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def check_parameter_counts(fbc: Path, prefix: Path, working: Path) -> bool:
    """Check the signed SHORT fields in FBS_PROC without huge fixtures."""
    limit = (1 << 15) - 1
    source = working / "parameters.bas"
    # Each instance or ellipsis occupies one slot in the formal list.
    cases = (
        ("ordinary", limit, "byval as integer", "", "", ""),
        ("optional", limit, "byval as integer = 0", "", "", ""),
        ("vararg", limit - 1, "byval as integer", "", ", ...", ""),
        ("method", limit - 1, "byval as integer", "type T\n x as integer\n", "", "end type\n"),
    )
    for name, maximum, formal, before, tail, after in cases:
        for count in (maximum, maximum + 1):
            formals = ", _\n".join([formal] * count)
            source.write_text(f"{before}declare sub f cdecl( _\n{formals}{tail})\n{after}",
                              encoding="ascii")
            result = subprocess.run([str(fbc), "-prefix", str(prefix), "-r", source.name],
                                    cwd=working, text=True, capture_output=True, timeout=60)
            output = result.stdout + result.stderr
            overflow = count > maximum
            if (result.returncode != int(overflow) or
                    ("Too many parameters" in output) != overflow or
                    "internal compiler error" in output.lower()):
                print(f"{name} with {count} formals failed (exit {result.returncode})\n{output}")
                return False
    # A malformed ellipsis reserves one placeholder. If recovery also
    # adds a real vararg, the matching definition gets a second error.
    for dots in (".", ".."):
        source.write_text(f"declare sub sample cdecl(byval as long, {dots})\n"
                          "sub sample cdecl(byval i as long, ...)\nend sub\n", encoding="ascii")
        result = subprocess.run([str(fbc), "-prefix", str(prefix), "-r", source.name],
                                cwd=working, text=True, capture_output=True, timeout=60)
        output = result.stdout + result.stderr
        if (result.returncode != 1 or "error 59:" not in output or
                output.count(" error ") != 1 or "Argument count mismatch" in output):
            print(f"incorrect recovery for {dots!r}\\n{output}")
            return False
    print("procedure parameter count boundaries passed")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--fbc", type=Path, required=True)
    parser.add_argument("--toolchain-prefix", type=Path,
                        help="Use runtime libraries from a separate native build")
    parser.add_argument("--backend", choices=("gcc", "llvm", "clang"), action="append")
    options = parser.parse_args()
    root = options.root.resolve()
    toolchain_prefix = (options.toolchain_prefix or root).resolve()
    compiler = root / "src/compiler"
    backends = options.backend or ["gcc"]
    if options.backend is None:
        if shutil.which(os.environ.get("LLC") or "llc"):
            backends.append("llvm")
        if shutil.which(os.environ.get("CLANG") or "clang"):
            backends.append("clang")
    sources = [root / "tests/compiler-support/storage.bas"]
    sources.extend(compiler / name for name in (
        "support/allocate.bas", "support/containers/list.bas", "support/containers/hash.bas",
        "support/containers/flist.bas", "support/containers/stack.bas",
        "support/containers/pool.bas", "support/strings/dstr.bas",
    ))
    rejected = (
        "add-overflow", "multiply-overflow", "align-overflow", "negative-size",
        "zero-allocation", "invalid-alignment", "negative-buffer",
    )
    with tempfile.TemporaryDirectory(prefix="fbc-storage-") as temporary:
        working = Path(temporary)
        try:
            if not check_parameter_counts(options.fbc.resolve(), toolchain_prefix, working):
                return 1
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"procedure parameter count check failed: {error}")
            return 1
        for backend in backends:
            executable = working / (backend + "-storage")
            command = [str(options.fbc.resolve()), "-prefix", str(toolchain_prefix),
                       "-i", str(root / "inc"), "-i", str(compiler), "-gen", backend,
                       "-exx", "-eassert", "-m", "storage", "-x", str(executable),
                       *(str(source) for source in sources)]
            try:
                built = subprocess.run(command, cwd=working, text=True, capture_output=True,
                                       timeout=120, check=False)
                if built.returncode:
                    print(f"{backend}: compilation failed\n{built.stdout}{built.stderr}")
                    return 1
                valid = subprocess.run([str(executable)], cwd=working, text=True,
                                       capture_output=True, timeout=30, check=False)
                if valid.returncode or valid.stdout.strip() != "compiler storage passed":
                    print(f"{backend}: storage failed\n{valid.stdout}{valid.stderr}")
                    return 1
                for case in rejected:
                    invalid = subprocess.run([str(executable), case], cwd=working, text=True,
                                             capture_output=True, timeout=10, check=False)
                    output = invalid.stdout + invalid.stderr
                    if invalid.returncode == 0 or "runtime error 4" not in output.lower():
                        print(f"{backend}/{case}: invalid size was not rejected safely\n{output}")
                        return 1
            except (OSError, subprocess.TimeoutExpired) as error:
                print(f"{backend}: {error}")
                return 1
            print(f"{backend}: storage and {len(rejected)} rejected-size cases passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

# end of test-compiler-storage.py
