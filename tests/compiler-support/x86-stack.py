"""Project: FreeBASIC x86 emitter regression tests
File: x86-stack.py
Purpose: Check emitted 32-bit stack accesses under register pressure.
Responsibilities: Compile the production helpers and verify their stack ranges.
This file intentionally does NOT require a 32-bit linker or emulate the CPU.
"""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def extract(source, name):
    text = source.read_text(encoding="utf-8")
    section = re.search(r"(?ms)^private sub " + name + r"\b.*?^end sub\b", text)
    if section is None:
        raise RuntimeError(f"Missing {name} from {source}")
    return section.group()


def check_saves(code):
    """The first dword is scratch. Each occupied register needs another slot."""
    allocated = int(code[0].split(", ")[1])
    if code[0] != f"sub esp, {allocated}" or code[-1] != f"add esp, {allocated}":
        return False
    saves = []
    restores = []
    for line in code:
        slot = re.search(r"\[esp\+(\d+)\]", line)
        if slot:
            slots = saves if line.index("[") < line.index(",") else restores
            slots.append(int(slot[1]))
    return saves == restores == list(range(4, allocated, 4)) and allocated >= 4


def check_clear(base, size, code):
    """Count every byte, including the final dword after a run of MMX stores."""
    stores = []
    cursor = count = 0
    for line in code:
        offset = re.search(r"\[ebp-(\d+)\]", line)
        if line.startswith("lea edi,"):
            cursor = int(offset[1])
        elif line.startswith("mov ecx,"):
            count = int(line.split(",")[1])
        elif line.startswith(("movq [edi]", "rep stosd")):
            width = 8 if line.startswith("movq") else 4
            stores.extend(range(cursor - count * width, cursor))
        elif offset:
            width = 8 if line.startswith("movq") else 4
            stores.extend(range(int(offset[1]) - width, int(offset[1])))
    return sorted(stores) == list(range(base, base + size))


def check(compiler, prefix, working):
    root = Path(__file__).resolve().parents[2]
    source = root / "src/compiler/backend/x86"
    header = working / "x86-stack-helpers.bi"
    sizes = (source / "emit.bi").read_text(encoding="utf-8")
    private = (source / "emit-private.bi").read_text(encoding="utf-8")
    floats = (source / "emit_SSE.bas").read_text(encoding="utf-8")
    # The extracted SSE helper uses the same operand check as the emitter.
    # All operands here are live. Treat a compiler diagnostic as a test failure.
    guard = re.search(r"(?ms)^#macro EMIT_REQUIRE_OPERAND\b.*?^#endmacro\b", private)
    if guard is None:
        raise RuntimeError("Missing SSE operand guard in emit-private.bi")
    header.write_text(
        "'' Project: FreeBASIC x86 emitter regression tests\n"
        "'' File: x86-stack-helpers.bi\n"
        "'' Purpose: Compile the production stack helpers in isolation.\n"
        "'' Responsibilities: Preserve the target widths and both emitters.\n"
        "'' This file intentionally does NOT contain register allocation.\n" +
        "\n".join(dict.fromkeys(re.findall(r"(?m)^const X86_\w+_BYTES = \d+", sizes))) +
        "\n" + "\n".join(re.findall(r"(?m)^const SSE_\w+ = [^\n]+", floats)) +
        "\n#define NULL 0\n#define errReportEx(code, site) end 1\n" + guard.group() +
        "\n" + extract(source / "emit_x86.bas", "hClearLocals") +
        "\n" + extract(source / "emit_SSE.bas", "hSINCOS_FAST_SSE") +
        "\n'' end of x86-stack-helpers.bi\n", encoding="utf-8")
    exe = working / "stack.exe"
    subprocess.run([compiler, "-prefix", prefix, "-gen", "gcc", "-exx", "-eassert",
                    "-i", working, Path(__file__).resolve().with_suffix(".bas"), "-x", exe],
                   cwd=working, check=True, timeout=120)
    output = subprocess.check_output([exe], cwd=working, text=True, timeout=60)
    failures = []
    cases = output.splitlines()
    for index, line in enumerate(cases):
        if not line.startswith(("SSE ", "CLEAR ")):
            continue
        end = index + 1
        while end < len(cases) and not cases[end].startswith(("SSE ", "CLEAR ")):
            end += 1
        code = cases[index+1:end]
        kind, first, second = line.split()
        if kind == "SSE":
            valid = check_saves(code)
        else:
            valid = check_clear(int(first), int(second), code)
        if not valid:
            failures.append(line)
    for name, expected in (("SSE", 16 * 2 * 2), ("CLEAR", 2 * 2 * 21)):
        if sum(line.startswith(name + " ") for line in cases) != expected:
            raise RuntimeError(f"Incomplete {name} observations")
        missed = [line for line in failures if line.startswith(name)]
        if missed:
            print(f"{name} failed {len(missed)} of {expected}, first case {missed[0]}")
    if failures:
        return 1
    print("x86 stack offsets passed")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fbc", type=Path, required=True)
    parser.add_argument("--prefix", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="fbc-x86-stack-") as temporary:
        raise SystemExit(check(args.fbc.resolve(), args.prefix.resolve(), Path(temporary)))

# end of x86-stack.py
