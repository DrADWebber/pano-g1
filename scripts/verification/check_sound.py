#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check that a WAV file ends with a tone on each side, from the simulated codec."""

import argparse
import array
import pathlib
import sys
import wave

RATE = 25e6 / 512
LENGTH = 2500       # samples at the end, 51 ms


def tone(samples):
    """The frequency, from when the wave goes up through its middle, and the amplitude."""
    middle = (max(samples) + min(samples)) / 2
    size = max(samples) - middle
    ups, below = [], False
    for i, v in enumerate(samples):
        if v < middle - size / 2:
            below = True
        elif below and v >= middle:
            before = samples[i - 1]
            ups.append(i - (v - middle) / (v - before) if v != before else i)
            below = False
    if len(ups) < 3 or size < 100:
        return 0, size
    return (len(ups) - 1) * RATE / (ups[-1] - ups[0]), size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wav")
    parser.add_argument("left", type=float, help="in Hz")
    parser.add_argument("right", type=float)
    parser.add_argument("--within", type=float, default=0.5, help="percent")
    parser.add_argument("--size", type=float, help="the amplitude, within 3 percent")
    args = parser.parse_args()
    with wave.open(args.wav) as file:
        data = array.array("h", file.readframes(file.getnframes()))
    good = len(data) >= 2 * LENGTH
    for side, want in enumerate((args.left, args.right)):
        got, size = tone(data[side::2][-LENGTH:]) if good else (0, 0)
        print(f"{('left', 'right')[side]}: {got:.1f} Hz, amplitude {size:.0f}")
        good = good and abs(got / want - 1) * 100 <= args.within
        good = good and (args.size is None or abs(size / args.size - 1) <= 0.03)
    print("PASS" if good else f"FAIL sound/{pathlib.Path(args.wav).stem}: want {args.left:g} and {args.right:g} Hz")
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
