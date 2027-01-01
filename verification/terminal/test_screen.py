#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The terminal's escape sequences, on the computer that runs the tests. SCREEN names the program."""

import os
import random
import subprocess
import sys
import unittest

ROWS, COLUMNS = 30, 80


class Screen:
    def __init__(self, data):
        data = data if isinstance(data, bytes) else data.encode("latin-1")
        out = subprocess.run([os.environ["SCREEN"]], input=data, capture_output=True, check=False)
        if out.returncode:
            raise AssertionError(out.stderr.decode()[:2000])
        first, *rows = out.stdout.decode().splitlines()
        self.row, self.column, self.cursor, self.scrolled = map(int, first.split())
        self.cells = [[int(r[4 * i:4 * i + 4], 16) for i in range(COLUMNS)] for r in rows]
        self.text = ["".join(chr(c & 0xFF) for c in r).rstrip() for r in self.cells]

    def look(self, row, column):
        """(colour, background)"""
        cell = self.cells[row - 1][column - 1]
        return cell >> 8 & 15, cell >> 12


NUMBERS = "\n".join(f"row {i}" for i in range(1, ROWS + 1))     # fills the screen


class TestScreen(unittest.TestCase):
    def rows(self, data, *want):
        got = Screen(data).text
        self.assertEqual(got[:len(want)], list(want))
        self.assertEqual("".join(got[len(want):]), "")

    def position(self, data, row, column):
        s = Screen(data)
        self.assertEqual((s.row, s.column), (row, column))

    def test_plain(self):
        self.rows("one\ntwo\r\nthree", "one", "two", "three")
        self.rows("wrong\rright", "right")
        self.rows("ab\b\bX\tY", "Xb      Y")
        self.rows("a\x07\x00\x7fb", "ab")
        self.position("\n\n", 3, 1)

    def test_wrap(self):
        self.position("x" * 80, 1, 81)          # the row is full, but the next has not begun
        self.rows("x" * 80 + "\ny", "x" * 80, "y")
        self.rows("x" * 81, "x" * 80, "x")
        self.position("x" * 80 + "\b", 1, 80)
        self.position("\t" * 20, 1, 80)

    def test_scroll(self):
        s = Screen(NUMBERS + "\nlast\n")
        self.assertEqual(s.text[0], "row 3")
        self.assertEqual(s.text[28:], ["last", ""])
        self.assertEqual(s.scrolled, 2)
        self.assertEqual(Screen(NUMBERS + "\x1b[5S").text[:26], [*(f"row {i}" for i in range(6, 31)), ""])
        self.assertEqual(Screen(NUMBERS + "\x1b[2T").text[1:4], ["", "row 1", "row 2"])
        self.assertEqual(Screen(NUMBERS + "\x1b[99S").text, [""] * ROWS)
        self.assertEqual(Screen(NUMBERS + "\x1b[H\x1bM").text[:2], ["", "row 1"])
        self.assertEqual(Screen(NUMBERS + "\x1bD").text[0], "row 2")

    def test_position(self):
        self.position("\x1b[5;7H", 5, 7)
        self.position("\x1b[5;7f\x1b[H", 1, 1)
        self.position("\x1b[99;99H", ROWS, COLUMNS)
        self.position("\x1b[0;0H", 1, 1)
        self.position("\x1b[10;10H\x1b[3A\x1b[2C\x1b[B\x1b[D", 8, 11)
        self.position("\x1b[10;10H\x1b[99A\x1b[99D", 1, 1)
        self.position("\x1b[10;10H\x1b[2E", 12, 1)
        self.position("\x1b[10;10H\x1b[2F", 8, 1)
        self.position("\x1b[10;10H\x1b[20G\x1b[3d", 3, 20)
        self.position("\x1b[4;5H\x1b[s\x1b[H\x1b[u", 4, 5)
        self.position("\x1b[4;5H\x1b7\x1b[H\x1b8", 4, 5)

    def test_erase(self):
        self.rows("abcdef\x1b[3D\x1b[K", "abc")
        self.rows("abcdef\x1b[3D\x1b[1K", "    ef")
        self.rows("abcdef\x1b[2K")
        self.rows("abcdef\x1b[4D\x1b[2X", "ab  ef")
        self.rows("abcdef\x1b[4D\x1b[2P", "abef")
        self.rows("abcdef\x1b[4D\x1b[2@", "ab  cdef")
        self.rows("abcdef\x1b[3G\x1b[999P", "ab")
        three = "one\ntwo\nthree\x1b[2;2H"
        self.rows(three + "\x1b[J", "one", "t")
        self.rows(three + "\x1b[1J", "", "  o", "three")
        self.rows(three + "\x1b[2J")
        self.rows(three + "\x1b[L", "one", "", "two", "three")
        self.rows(three + "\x1b[M", "one", "three")
        self.assertEqual(Screen(three + "\x1b[M").scrolled, 0)

    def test_colours(self):
        s = Screen("a\x1b[31mb\x1b[1mc\x1b[44md\x1b[7me\x1b[mf\x1b[95;103mg\x1b[39;49mh\x1b[38;5;1mi")
        want = [(7, 0), (1, 0), (9, 0), (9, 4), (4, 9), (7, 0), (13, 11), (7, 0), (7, 0)]
        self.assertEqual([s.look(1, i) for i in range(1, 10)], want)
        self.assertEqual(Screen("\x1b[41m\x1b[K").look(1, 80)[1], 1)

    def test_other_sequences(self):
        self.rows("a\x1b[?1049hb\x1b[>cc\x1b(Bd\x1b]0;title\x07e\x1b]0;title\x1b\\f\x1b[6ng", "abcdefg")
        self.assertEqual(Screen("\x1b[?25l").cursor, 0)
        self.assertEqual(Screen("\x1b[?25l\x1b[?25h").cursor, 1)
        self.rows("a\x1b[3\x18b\x1b[1;2;3;4;5;6;7;8;9;10;11mc", "abc")
        self.rows("a\x1b[2\nCb", "a", "  b")     # a control character works within a sequence
        self.rows("junk\x1bcnew", "new")

    def test_anything(self):
        """Nothing that arrives may write outside the screen. The program is built to notice that."""
        for seed in range(150):
            rng = random.Random(seed)
            data = b""
            while len(data) < 20_000:
                final = bytes([rng.randrange(0x40, 0x7F)])
                numbers = b";".join(str(rng.choice((0, 1, 2, 29, 30, 31, 79, 80, 81, 65535, 99999))).encode()
                                    for _ in range(rng.randrange(4)))
                data += rng.choice((rng.randbytes(5), b"\x1b[" + numbers + final, b"text" * rng.randrange(30),
                                    b"\n" * rng.randrange(4), b"\x1b" + final))
            Screen(data)


if __name__ == "__main__":
    result = unittest.main(exit=False).result
    bad = len(result.failures) + len(result.errors)
    print(f"RESULT {result.testsRun - bad} of {result.testsRun} tests")
    sys.exit(bad != 0)
