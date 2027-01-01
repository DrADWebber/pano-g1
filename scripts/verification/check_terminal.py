#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Read the text from a picture of the terminal, and compare it with what the "terminal" sample prints."""

import argparse
import os
import pathlib
import re
import sys

COLUMNS, ROWS = 80, 30
HEADER = b"P6\n640 480\n255\n"
PALETTE = ("000000 aa0000 00aa00 aa5500 0000aa aa00aa 00aaaa aaaaaa "
           "555555 ff5555 55ff55 ffff55 5555ff ff55ff 55ffff ffffff").split()
BLACK, RED, GREEN, BROWN, GREY, LIGHT_GREEN = 0, 1, 2, 3, 7, 10


def font():
    """Zephyr's 10x16 font as {rows of 8 pixels: character}, without its empty columns."""
    source = (pathlib.Path(os.environ["ZEPHYR_BASE"]) / "subsys/fb/cfb_fonts.c").read_text()
    table = source[source.index("cfb_font_1016["):]
    table = re.sub(r"/\*.*?\*/", "", table[table.index("{"):table.index("};")], flags=re.S)
    data = [int(v, 16) for v in re.findall(r"0x[0-9a-fA-F]{2}", table)]
    glyphs = {}
    for c in range(95):
        columns = [data[20 * c + 2 * x] | data[20 * c + 2 * x + 1] << 8 for x in range(10)]
        first = next((x for x in range(2) if columns[x]), 2)
        rows = [[columns[first + x] >> y & 1 for x in range(8)] for y in range(16)]
        if chr(32 + c) == "0":
            rows[7][3:5] = rows[8][3:5] = [1, 1]    # the terminal's own dot
        glyphs[tuple(map(tuple, rows))] = chr(32 + c)
    assert len(glyphs) == 95, "two characters look the same"
    return glyphs


def read_cell(pixels, row, column, glyphs):
    """(character, colour, background). The colour of a space cannot be seen."""
    area = []
    for y in range(16):
        start = 3 * ((row * 16 + y) * 640 + column * 8)
        area.append([PALETTE.index(pixels[start + 3 * x:start + 3 * x + 3].hex()) for x in range(8)])
    colours = {c for line in area for c in line}
    if len(colours) == 1:
        return " ", None, colours.pop()
    if len(colours) == 2:
        for front in colours:
            shape = tuple(tuple(int(c == front) for c in line) for line in area)
            if shape in glyphs:
                return glyphs[shape], front, (colours - {front}).pop()
    raise ValueError(f"row {row + 1}, column {column + 1} is not a character")


def expected():
    """The rows that the sample leaves, without the one from the log."""
    lines = [f"line {i} of 60, which the terminal has to scroll" for i in range(1, 61)]
    lines += ["", "green red  on brown  reverse", "0123456789" * 8, "0123456789", "right"]
    lines = lines[-ROWS:]
    lines[4] = lines[4].ljust(69) + "at 5, 70"
    return lines


def read_picture(path):
    """All cells of a picture file, as rows of (character, colour, background)"""
    data = pathlib.Path(path).read_bytes()
    if not data.startswith(HEADER) or len(data) != len(HEADER) + 3 * 640 * 480:
        raise ValueError("not a picture of 640x480")
    glyphs = font()
    return [[read_cell(data[len(HEADER):], r, c, glyphs) for c in range(COLUMNS)] for r in range(ROWS)]


def text_of(cells):
    return ["".join(cell[0] for cell in row).rstrip() for row in cells]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("picture", type=pathlib.Path)
    try:
        cells = read_picture(parser.parse_args().picture)
    except ValueError as error:
        print(f"FAIL {error}")
        return 1
    text = text_of(cells)
    want = expected()
    # The log line replaces row 29, from its start. The rest of that row stays.
    log = re.match(r"\[\d\d:\d\d:\d\d\.\d{3},\d{3}\] <wrn> sample: from the log", text[28])
    problems = [] if log else [f"no log line, but {text[28]!r}"]
    problems += [f"row {i + 1} is {got!r}, not {line!r}"
                 for i, (got, line) in enumerate(zip(text, want, strict=True)) if i != 28 and got != line]
    row = next((i for i, line in enumerate(want) if line.startswith("green")), 0)
    colours = {0: (LIGHT_GREEN, BLACK), 6: (RED, BLACK), 11: (BLACK, BROWN), 21: (BLACK, GREY), 27: (BLACK, GREY)}
    problems += [f"wrong colours at row {row + 1}, column {c + 1}: {cells[row][c]}"
                 for c, want_colours in colours.items() if cells[row][c][1:] != want_colours]
    # The cursor is at the start of the last row, and swaps the colours of what is there.
    if cells[29][0][2] != GREY:
        problems.append(f"no cursor at the start of the last row, but {cells[29][0]}")
    print("\n".join(text))
    if problems:
        print("FAIL " + "\nFAIL ".join(problems))
        return 1
    print("RESULT the terminal shows what was printed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
