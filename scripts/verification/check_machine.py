#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check the picture of the "lynx", the "c64", the "nes", the "sms" or the "zx" sample, from the simulated DAC."""

import argparse
import pathlib
import sys

HEADER = b"P6\n640 480\n255\n"

# The Commodore 64's colours, 4 bits each of red, green and blue
C64_COLOURS = (0x000, 0xFFF, 0x633, 0x7AA, 0x748, 0x584, 0x327, 0xBC7, 0x752, 0x430, 0x965, 0x444, 0x666, 0x9D8, 0x66B,
               0x999)
JOYSTICK = 0x5      # what the sample holds down: up and left on the C64, button A and option 1 on the Lynx
OPTION_1_A = 0x9
SPACE = 7           # the first bar of the C64 while the space bar is down


# Some of the NES's 64 colours: one for the keys (up and A), the bars 0x11 to 0x1C, and white for the sprite
NES_KEYS = 0x333500
NES_BARS = (0x155FD9, 0x4240FF, 0x7527FE, 0xA01ACC, 0xB71E7B, 0xB53120, 0x994E00, 0x6B6D00, 0x388700, 0x0C9300,
            0x008F32, 0x007C8D)
NES_WHITE = 0xFFFEFF


# Some of the Master System's 64 colours: one for the keys (up and the first button), the border and the sprite
SMS_KEYS = 0x11
SMS_BORDER = 0x24
SMS_WHITE = 0x3F


def lynx(x, y):
    """16 bars, and a key in the first one."""
    if not 36 <= y < 480 - 36:
        return bytes(3)
    bar = x // 40
    return bytes(17 * c for c in (15 - bar, bar or OPTION_1_A, 5))


def c64(x, y):
    """40 columns of colours with a sprite over them. The border and the first column show the keys."""
    x, y = x // 2, y // 2
    if not 20 <= y < 220:
        colour = JOYSTICK
    elif 76 <= x < 100 and 70 <= y < 91:
        colour = 1
    else:
        colour = x // 8 % 16 if x >= 8 else SPACE
    return bytes(17 * (C64_COLOURS[colour] >> shift & 15) for shift in (8, 4, 0))


def nes(x, y):
    """32 columns: the keys, three bars, and so on, with a sprite over them and black sides."""
    x, y = x // 2 - 32, y // 2
    if not 0 <= x < 256:
        colour = 0
    elif 100 <= x < 108 and 101 <= y < 109:
        colour = NES_WHITE
    elif x // 8 % 4 == 0:
        colour = NES_KEYS
    else:
        colour = NES_BARS[x // 32 % 4 * 3 + x // 8 % 4 - 1]
    return bytes(17 * (((colour >> shift & 255) * 15 + 127) // 255) for shift in (16, 8, 0))


def sms(x, y):
    """32 columns in 16 colours, of which the first shows the keys, with a sprite over them and a border."""
    x, y = x // 2 - 32, y // 2 - 24
    if not (0 <= x < 256 and 0 <= y < 192):
        colour = SMS_BORDER
    elif 100 <= x < 108 and 100 <= y < 108:
        colour = SMS_WHITE
    else:
        colour = x // 8 % 16 * 4 + 1 if x // 8 % 16 else SMS_KEYS
    return bytes(85 * (colour >> shift & 3) for shift in (0, 2, 4))


def zx(x, y):
    """32 columns in 16 colours with a white square over them. The first two characters show the joystick (up and
    right) and the tape, and the border shows the keys (space and M)."""
    x, y = x // 2 - 32, y // 2 - 24
    if not (0 <= x < 256 and 0 <= y < 192):
        colour = 5
    elif 96 <= x < 104 and 96 <= y < 104:
        colour = 15
    elif y < 8 and x < 16:
        colour = (9, 15)[x // 8]
    else:
        colour = x // 8 % 16
    level = 0xFF if colour & 8 else 0xDD
    return bytes(level if colour & bit else 0 for bit in (2, 4, 1))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("machine", choices=("lynx", "c64", "nes", "sms", "zx"))
    parser.add_argument("picture", type=pathlib.Path)
    args = parser.parse_args()
    expected = {"lynx": lynx, "c64": c64, "nes": nes, "sms": sms, "zx": zx}[args.machine]
    data = args.picture.read_bytes()
    want = HEADER + b"".join(expected(x, y) for y in range(480) for x in range(640))
    if len(data) != len(want):
        print("FAIL not a picture of 640x480")
        return 1
    for i in range(len(HEADER), len(want), 3):
        if data[i:i + 3] != want[i:i + 3]:
            pixel = (i - len(HEADER)) // 3
            place, got = f"{pixel % 640}, {pixel // 640}", data[i:i + 3].hex()
            print(f"FAIL picture/pixel: {place} is {got}, not {want[i:i + 3].hex()}")
            return 1
    print("RESULT the machine's picture is right")
    return 0


if __name__ == "__main__":
    sys.exit(main())
