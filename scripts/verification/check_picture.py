#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check the picture that the "screen" sample draws, from the simulated DAC."""

import argparse
import pathlib
import sys

WIDTH, HEIGHT = 640, 480
HEADER = b"P6\n640 480\n255\n"
BARS = (0xFF, 0xFC, 0x1F, 0x1C, 0xE3, 0xE0, 0x03, 0x00)


def colour(i):
    return bytes(((i >> 5) * 255 // 7, (i >> 2 & 7) * 255 // 7, (i & 3) * 255 // 3))


def expected(x, y):
    """The colour of a pixel, or None where the text is."""
    if x in (0, WIDTH - 1) or y in (0, HEIGHT - 1):
        return colour(0xE0)
    if y < 200:
        return colour(BARS[x // 80])
    if 64 <= x < 576 and 220 <= y < 348:
        return colour((y - 220) // 16 * 32 + (x - 64) // 16)
    return None if 360 <= y < 420 else colour(0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("picture", type=pathlib.Path)
    data = parser.parse_args().picture.read_bytes()
    if not data.startswith(HEADER) or len(data) != len(HEADER) + 3 * WIDTH * HEIGHT:
        print("FAIL not a picture of 640x480")
        return 1
    pixels = data[len(HEADER):]
    text = 0
    for y in range(HEIGHT):
        for x in range(WIDTH):
            got, want = pixels[3 * (y * WIDTH + x):][:3], expected(x, y)
            if want is None:
                text += got == colour(0xFF)
            elif got != want:
                print(f"FAIL pixel {x}, {y} is {got.hex()} instead of {want.hex()}")
                return 1
    if not 1000 < text < 20000:
        print(f"FAIL {text} pixels of text")
        return 1
    print(f"RESULT picture correct, with {text} pixels of text")
    return 0


if __name__ == "__main__":
    sys.exit(main())
