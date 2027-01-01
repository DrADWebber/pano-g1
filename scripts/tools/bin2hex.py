#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Convert a firmware binary to a hex file with one 32-bit word per line, for the memories."""

import argparse
import pathlib
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path, help="output path without the .hex ending")
    parser.add_argument("--size", type=lambda s: int(s, 0), default=0,
                        help="fill up to this many bytes with zeros")
    args = parser.parse_args()

    data = args.binary.read_bytes()
    if args.size and len(data) > args.size:
        print(f"error: {args.binary} is {len(data)} bytes, but the memory holds {args.size}",
              file=sys.stderr)
        return 1
    data += bytes(max(args.size - len(data), -len(data) % 4))

    words = [data[i:i + 4] for i in range(0, len(data), 4)]
    pathlib.Path(f"{args.output}.hex").write_text(
        "".join(f"{int.from_bytes(w, 'little'):08x}\n" for w in words))
    return 0


if __name__ == "__main__":
    sys.exit(main())
