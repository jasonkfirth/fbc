#!/usr/bin/env python3
"""Project: Dark Castle macOS port
File: macos-stage-darkcastle.py
Purpose: Stage a native build of the engine with an original playable room.
The checkout is copied before its Windows paths and presentation are adapted.
"""

import argparse
import csv
from pathlib import Path
import re
import runpy
import shutil
import tempfile


def write_room(path):
    # MapWrite in maplib.bas emits the header, bounded light/overlay records,
    # then eight records per cell. This room has one walkable raised gallery.
    with path.open("w", newline="", encoding="ascii") as output:
        writer = csv.writer(output, lineterminator="\n", quoting=csv.QUOTE_NONNUMERIC)
        writer.writerow([382, 260, 9, 9, 16, 0.75, 100, 100, 100, 4, 0, 4, 6,
                         0, 0, 1, "Stone workshop"])
        for _ in range(9):
            writer.writerow([0] * 11)
        for _ in range(38):
            writer.writerow([0] * 7 + [""] + [0] * 6)
        for x in range(9):
            for y in range(9):
                rim = int(x in (0, 8) or y in (0, 8))
                floor = 1 + int(2 <= x <= 6 and 2 <= y <= 3)
                writer.writerow([x, y, rim * 4, floor, 0, "", 0])
                writer.writerow([x, y, "wall0002.pcx", "wall0002.pcx",
                                 "wall0001.pcx", "wall0001.pcx"])
                writer.writerow([x, y, "", "", "wall0001.pcx", "wall0001.pcx"])
                for fields in (6, 6, 4, 4, 3):
                    writer.writerow([x, y] + [0] * fields)


def replace_one(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected one occurrence of {old!r}")
    return text.replace(old, new)


def adapt_sources(sources):
    for file in sources.iterdir():
        if file.suffix.lower() not in (".bas", ".bi"):
            continue
        text = file.read_text(encoding="latin1")
        text = re.sub(r'"(?:maps|data|textures|resources)\\[^"]*"',
                      lambda match: match[0].replace(chr(92), "/"), text, flags=re.I)
        if file.name == "DCastle.bas":
            text = replace_one(text, "  InitPcxFonts()\n", "")
            text = replace_one(text, "  SCREEN 18,16,3,FB.GFX_FULLSCREEN",
                               '  WINDOWTITLE "Dark Castle"\n  IF SCREENRES(AX0, AY0, 32, 3) <> 0 THEN END 1')
            text = replace_one(text, "MapExecute(epmap(mcode-1000))",
                               "MapExecute(RTRIM(epmap(mcode-1000)))")
        elif file.name == "menlib.bas":
            text = replace_one(text, "    SetBackground(bfile)",
                               "    LINE (0,0)-(AX0-1,AY0-1), RGB(26,31,39), BF")
        elif file.name == "menlib.bi":
            text = text.replace("RGB(0,0,180)", "RGB(205,214,226)")
        elif file.name == "pcxlib.bi":
            text = replace_one(text, "CONST TRANCOLHI = &HFF00FF",
                               "CONST TRANCOLHI = RGB(255,0,255)")
        elif file.name == "pcxlib.bas":
            text = replace_one(text, "  OPEN filename FOR BINARY AS #file\n",
                               "  IF OPEN(filename FOR BINARY ACCESS READ AS #file) <> 0 THEN\n"
                               "    ax = 0\n    ay = 0\n    EXIT SUB\n  ENDIF\n")
        elif file.name == "texlib.bas":
            # The original DOS file loader accepted padded, fixed-width names.
            text = text.replace(" + TexName", " + RTRIM(TexName)")
            text = text.replace("LCASE(RIGHT$(TexName,4))", "LCASE(RIGHT$(filename,4))")
            text = replace_one(text, "    'Return texture size",
                               "    IF tax <= 0 ORELSE tay <= 0 THEN\n"
                               "      tax = 1: tay = 1\n      imgpx1(0) = 0\n    ENDIF\n"
                               "    'Return texture size")
        elif file.name == "conlib.bas":
            start = text.index("SUB PCXFPrintStrVS(")
            end = text.index("END SUB", start)
            text = text[:start] + """SUB PCXFPrintStrVS(px AS INTEGER, py AS INTEGER, strn AS STRING)
  DIM AS INTEGER position = px
  IF pcxcenter = 1 THEN position = (AX0 - LEN(strn) * 8) \\ 2
  DRAW STRING (position, py), strn, modcol
""" + text[end:]
        elif file.name == "maplib.bas":
            text = replace_one(text, '  IF cmap.object <> "" AND cmap.objheight < 2 THEN',
                               '  IF RTRIM(cmap.object) <> "" AND cmap.objheight < 2 THEN')
            bounds = ("  IF cx < 0 OR cy < 0 OR cx >= rattrptr->ax OR "
                      "cy >= rattrptr->ay THEN EXIT FUNCTION\n")
            text = replace_one(text, "  cmap = cmapptr[cx*(MAXCELLY+1)+cy]",
                               bounds + "  cmap = cmapptr[cx*(MAXCELLY+1)+cy]")
        elif file.name == "gamlib.bas":
            text = replace_one(text, "'Force infobox refresh flag",
                               "' The room background is retained on graphics page 2.\n"
                               "DIM SHARED AS INTEGER gameRoomActive\n\n"
                               "'Force infobox refresh flag")
            text = replace_one(text, '  WINDOWTITLE "DARK CASTLE v1.0"',
                               '  gameRoomActive = 1\n  WINDOWTITLE "DARK CASTLE v1.0"')
            text = replace_one(text, "      _MapWInitView()\n      _MapWStoreWindow(2)",
                               "      _MapWInitView()\n      SCREENCOPY 1,2")
            text = replace_one(text, "\nEND SUB\n\n'Refresh daemon",
                               "\n  gameRoomActive = 0\nEND SUB\n\n'Refresh daemon")
            text = replace_one(text, "  _MapWRestoreWindow(2)",
                               "  IF gameRoomActive THEN\n    SCREENCOPY 2,1\n  ELSE\n"
                               "    _MapWRestoreWindow(2)\n  ENDIF")
            text = text.replace("    IF code = 0 THEN AutomSubExecute(1)",
                                "    IF code = 0 THEN\n      AutomSubExecute(0)\n      SLEEP 10, 1\n    ENDIF")
            text = text.replace("CASE -134,-107 'F12,Close window -> exit",
                                "CASE 27,-134,-107 'Escape, F12 or Close")
        file.write_text(text, encoding="latin1", newline="\r\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir()
    shutil.copytree(args.checkout / "src", args.output / "src")
    shutil.copytree(args.checkout / "data", args.output / "data")
    shutil.copy2(args.checkout / "LICENSE", args.output)
    workshop = runpy.run_path(str(Path(__file__).with_name("fb-corpus-darkcastle-game.py")))
    with tempfile.TemporaryDirectory() as scratch:
        room = Path(scratch) / "room.map"
        write_room(room)
        workshop["workshop_assets"](args.output, room)
    (args.output / "objects.dat").write_text("0\n", encoding="ascii")
    shutil.copy2(args.output / "data/etypes.dat", args.output)
    shutil.copy2(args.output / "data/linkpoints.dat", args.output)
    adapt_sources(args.output / "src")


if __name__ == "__main__":
    main()

# end of macos-stage-darkcastle.py
