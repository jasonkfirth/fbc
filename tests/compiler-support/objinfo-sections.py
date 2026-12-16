"""Project: FreeBASIC compiler object metadata tests.
File: objinfo-sections.py
Purpose: Verify section and archive boundaries for both object word sizes.
Responsibilities: Construct small relocatable objects and check dependency reads.
This test does not depend on external assemblers for the simulated targets.
"""
import argparse
import os
from pathlib import Path
import shutil
from struct import pack
import subprocess
import tempfile


INFO = b'-l\0fixture\0'


def coff(bits, info=INFO):
    machine = 0x8664 if bits == 64 else 0x14c
    header = pack('<HHIIIHH', machine, 1, 0, 0, 0, 0, 0)
    section = pack('<8s8xII16x', b'.fbctinf', len(info), 60)
    return header + section + info


def elf(bits, shorten_names=False, abi=0, names_type=3, info_type=1):
    # The reserved null section precedes .shstrtab and the FBC section.
    wide = bits == 64
    word = 'Q' if wide else 'I'
    header_size, section_size = (64, 64) if wide else (52, 40)
    strings = b'\0.shstrtab\0.fbctinf\0'
    offset = header_size + 3 * section_size
    ident = b'\x7fELF' + bytes((2 if wide else 1, 1, 1, abi))
    header = pack('<16sHHI' + word * 3 + 'I6H', ident, 1, 62 if wide else 3,
                  1, 0, 0, header_size, 0, header_size, 0, 0, section_size, 3, 1)

    def section(name, kind, pos, size):
        return pack('<II' + word * 4 + 'II' + word * 2,
                    name, kind, 0, 0, pos, size, 0, 0, 1, 0)

    return (header + bytes(section_size) +
            section(1, names_type, offset, len(strings) - int(shorten_names)) +
            section(strings.index(b'.fbctinf'), info_type, offset + len(strings), len(INFO)) +
            strings + INFO)


def macho(bits, short_command=False):
    wide = bits == 64
    word = 'Q' if wide else 'I'
    # LC_SEGMENT includes the section headers but excludes their data.
    command_size = 72 + 80 if wide else 56 + 68
    header = pack('<7I', 0xfeedfacf if wide else 0xfeedface,
                  0x1000007 if wide else 7, 3, 1, 1, command_size, 0)
    if wide:
        header += bytes(4)
    segment = pack('<II16x' + word * 4 + '4I', 0x19 if wide else 1,
                   command_size - int(short_command), 0, 0, 0, 0, 0, 0, 1, 0)
    section = pack('<16s16x' + word * 2 + 'I', b'fbctinf', 0, len(INFO),
                   len(header) + command_size)
    return header + segment + section.ljust(command_size - len(segment), b'\0') + INFO


def hunk():
    # HUNK_UNIT, HUNK_NAME and HUNK_DATA store counts in big-endian longwords.
    data = INFO.ljust((len(INFO) + 3) // 4 * 4, b'\0')
    return (pack('>4I', 999, 0, 1000, 2) + b'.fbctinf' +
            pack('>2I', 1002, len(data) // 4) + data + pack('>I', 1010))


def archive(obj, extra=0):
    def member(name, data, overrun=0):
        size = len(data) + overrun
        header = f'{name:<16}{0:<12}{0:<6}{0:<6}{644:<8}{size:<10}`\n'
        return header.encode('ascii') + data + (b'\n' if len(data) % 2 else b'')
    return b'!<arch>\n' + member('/', b'index') + member('__fb_ct.inf/', obj, extra)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fbc', required=True)
    parser.add_argument('--prefix', required=True, type=Path)
    parser.add_argument('--work-dir', required=True, type=Path)
    parser.add_argument('--backend', default='gcc')
    args = parser.parse_args()
    source = Path(__file__).resolve()
    compiler = source.parents[2] / 'src/compiler'
    args.work_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.work_dir) as directory:
        work = Path(directory).resolve()
        program = work / ('reader.exe' if os.name == 'nt' else 'reader')
        fixture = shutil.copy(source.with_suffix('.bas'), work)
        subprocess.run([args.fbc, '-prefix', str(args.prefix), '-i', str(compiler),
                        '-i', str(args.prefix / 'inc'), '-gen', args.backend, '-O', '2',
                        '-w', 'pedantic', fixture, '-x', str(program)], check=True, timeout=120)

        def check(target, data, valid, suffix='.o'):
            path = work / ('sample' + suffix)
            path.write_bytes(data)
            result = subprocess.run([program, target, path], check=True, timeout=10,
                                    stdout=subprocess.PIPE)
            expected = [b'fixture'] if valid else []
            if result.stdout.splitlines() != expected:
                raise AssertionError((target, suffix, len(data), expected, result.stdout))

        # Native Amiga libraries concatenate units. Cross tools also use ar.
        unit = hunk()
        check('hunk', unit, True)
        check('hunk', unit + unit, True, '.a')
        check('hunk', archive(unit), True, '.a')
        check('hunk', unit[:-1], False, '.a')

        for bits in (32, 64):
            for name, writer in [('coff', coff), ('elf', elf), ('mach', macho)]:
                target = name + str(bits)
                data = writer(bits)
                check(target, data, True)
                check(target, data[:-1], False)
                check(target, archive(data), True, '.a')
                check(target, archive(data, extra=2), False, '.a')
            # A size field has decimal digits followed by spaces. Check
            # a special member so accepting a bad header exposes a later one.
            library = archive(coff(bits))
            size = b'5         '
            assert library.count(size) == 1
            for invalid in (b'5 6       ', b'5-        ', b'9999999999'):
                check(f'coff{bits}', library.replace(size, invalid), False, '.a')
            check(f'coff{bits}', library.replace(b'`\n', b'!\n', 1), False, '.a')
            check(f'coff{bits}', coff(bits, b'-l\0fixture'), False)
            check(f'coff{bits}', coff(bits, b'-l\0'), False)
            check(f'coff{bits}', coff(bits, b'\x10\x01\x08fixture'), False)
            check(f'elf{bits}', elf(bits, abi=3), True)
            check(f'elf{bits}', elf(bits, shorten_names=True), False)
            check(f'elf{bits}', elf(bits, names_type=1), False)  # not SHT_STRTAB
            check(f'elf{bits}', elf(bits, info_type=8), False)  # SHT_NOBITS
            check(f'mach{bits}', macho(bits, short_command=True), False)
            check(f'coff{bits}', coff(bits, b'\x10\x01\x08fixture\0\0\0'), True)
    print('OBJINFO_SECTIONS_PASS')


if __name__ == '__main__':
    main()

# end of objinfo-sections.py
