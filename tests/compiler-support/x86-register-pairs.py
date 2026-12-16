"""FreeBASIC x86 backend tests
File: x86-register-pairs.py
Check both halves of every register pair and every indexed address.
Use the actual move callback with a small instruction sink, without
building the compiler or requiring a 32-bit runtime.
"""
import argparse
from itertools import permutations
import os
from pathlib import Path
import re
import subprocess
import tempfile


def check_moves(moves, dst, src, other):
    # The six allocatable registers start with distinct values. An indexed
    # source is readable only while its address register is undisturbed.
    registers = list(range(6))
    expected = registers.copy()
    low, high = dst
    expected[low], expected[high] = (src, other) if other is not None else ('low', 'high')
    for instruction in moves.rstrip('|').split('|'):
        op, left, right = instruction.replace(',', ' ').split()
        target = int(left)
        if op == 'xchg':
            origin = int(right)
            registers[target], registers[origin] = registers[origin], registers[target]
        elif op == 'mov':
            if right in ('low', 'high'):
                if registers[src] != src:
                    raise AssertionError(f'address register {src} overwritten by {moves}')
                registers[target] = right
            else:
                registers[target] = registers[int(right)]
        else:
            raise AssertionError(instruction)
    if registers != expected:
        raise AssertionError((moves, registers, expected))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fbc', required=True)
    parser.add_argument('--prefix', required=True)
    parser.add_argument('--work-dir', required=True, type=Path)
    parser.add_argument('--backend', action='append')
    args = parser.parse_args()
    fixture = Path(__file__).resolve().with_suffix('.bas')
    compiler = fixture.parents[2] / 'src/compiler'
    source = (compiler / 'backend/x86/emit_x86.bas').read_text(encoding='latin-1')
    callback, = re.findall(r'^private sub _emitLOADL2L\b.*?^end sub', source, re.M | re.S)
    for op in ('LOADL2L', 'MOVL'):
        if f'_opFnTB(EMIT_OP_{op}).bop = @_emitLOADL2L' not in source:
            raise AssertionError(f'{op} no longer uses the tested callback')
    with tempfile.TemporaryDirectory(dir=args.work_dir.resolve(strict=True)) as directory:
        path = Path(directory) / fixture.name
        path.write_text(fixture.read_text().replace("' @PRODUCTION_CALLBACK@", callback))
        for backend in args.backend or ['gcc', 'clang']:
            program = path.with_suffix('.exe' if os.name == 'nt' else '')
            subprocess.run([args.fbc, '-prefix', args.prefix, '-i', compiler, '-gen', backend,
                            path, '-x', program], check=True, timeout=120)
            output = subprocess.check_output([program], text=True, timeout=30).splitlines()
            lines = iter(output)
            for dst in permutations(range(6), 2):
                for src in range(6):
                    for other in range(6):
                        if src != other:
                            check_moves(next(lines), dst, src, other)
                    check_moves(next(lines), dst, src, None)
            if next(lines, None) is not None:
                raise AssertionError('unexpected extra instructions')
            print(f'X86_REGISTER_PAIRS_PASS {backend} {len(output)}')


if __name__ == '__main__':
    main()

# end of x86-register-pairs.py
