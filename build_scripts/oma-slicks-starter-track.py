#!/usr/bin/env python3
"""
Project: FreeBASIC OMA game packages
File: oma-slicks-starter-track.py
Purpose: Author a small starter circuit for a self-contained Open Slicks package.
Responsibilities: Encode the road layout, starting grid, and three lap gates.
This file intentionally does NOT contain data from the original Slicks releases.
"""

import argparse
from pathlib import Path
import struct


def circuit():
    # Version 2 stores 320x200 dimensions at 0x170 and two NUL-terminated
    # names at 0x17A. The header points to the count after four start words.
    contents = bytearray(0x17A)
    contents[2:4] = b"SS"
    contents[5] = 2
    struct.pack_into(">HH", contents, 0x170, 320, 200)
    contents.extend(b"One Man Army\0Starter Circuit\0")
    # The starting car faces east. Grid coordinates are in eighths of a pixel.
    contents.extend(struct.pack(">HHHH", 150 * 8, 47 * 8, 130 * 8, 47 * 8))
    struct.pack_into(">H", contents, 6, len(contents))

    # Road block 0x09 is 22x45 at rotation 0 and 45x22 at rotation 1.
    # Overlap the final straight in each run so the corners stay connected.
    road = []
    for x in (*range(35, 261, 22), 263):
        road.extend(((x, 25, 0), (x, 130, 0)))
    for y in (*range(25, 152, 22), 153):
        road.extend(((35, y, 1), (240, y, 1)))
    contents.extend(struct.pack(">H", len(road)))
    for x, y, rotation in road:
        contents.extend(struct.pack(">HBBB", x, y, 0x09, rotation))

    # Cross the right, bottom, and left sides before the start line counts.
    gates = ((241, 100, 284, 100), (145, 131, 145, 174), (36, 100, 79, 100))
    contents.extend(struct.pack(">H", len(gates)))
    for x1, y1, x2, y2 in gates:
        contents.extend(struct.pack(">HBHB", x1, y1, x2, y2))
    return contents


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.write_bytes(circuit())


if __name__ == "__main__":
    main()

# end of oma-slicks-starter-track.py
