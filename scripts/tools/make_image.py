#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Make the parts of the G1's flash that the network loader reads.

  make_image.py zephyr zephyr.bin zephyr.img
  make_image.py identity 00:1c:02:12:34:56 identity.img

Write them with g1flash:

  g1flash.py write <address> --data 0xC0000:zephyr.img --data 0xF0000:identity.img

The identity is this unit's Ethernet address, as "g1flash.py info" shows it. Write it together with the
first bitstream. The formats are in docs/spec/README.md.
"""

import argparse
import pathlib
import re
import struct
import sys
import zlib

IMAGE_OFFSET, IDENTITY_OFFSET = 0xC0000, 0xF0000
HEADER_PAGE = 256
IMAGE_MAX = IDENTITY_OFFSET - IMAGE_OFFSET - HEADER_PAGE


def with_crc(fields: bytes) -> bytes:
    return fields + struct.pack("<I", zlib.crc32(fields))


def zephyr_image(binary: bytes, entry: int = 0) -> bytes:
    if not binary or len(binary) > IMAGE_MAX:
        raise ValueError(f"the program is {len(binary)} bytes; it must be 1 to {IMAGE_MAX}")
    if not 0 <= entry < len(binary):
        raise ValueError(f"entry point 0x{entry:X} is outside the program")
    header = with_crc(struct.pack("<4sIII", b"PG1Z", len(binary), entry, zlib.crc32(binary)))
    return header.ljust(HEADER_PAGE, b"\xff") + binary


def identity_image(mac: str) -> bytes:
    if not re.fullmatch(r"([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", mac):
        raise ValueError(f"{mac!r} is not an Ethernet address like 00:1c:02:12:34:56")
    raw = bytes.fromhex(mac.replace(":", ""))
    if raw[0] & 1 or raw == bytes(6):
        raise ValueError(f"{mac} is not the address of a single device")
    return with_crc(struct.pack("<4s6s2x", b"PG1M", raw))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="kind", required=True)
    z = sub.add_parser("zephyr", help="wrap zephyr.bin for the loader")
    z.add_argument("binary", type=pathlib.Path)
    z.add_argument("output", type=pathlib.Path)
    z.add_argument("--entry", type=lambda s: int(s, 0), default=0, help="entry point (default: 0)")
    i = sub.add_parser("identity", help="store the unit's Ethernet address")
    i.add_argument("mac")
    i.add_argument("output", type=pathlib.Path)
    args = parser.parse_args()
    try:
        if args.kind == "zephyr":
            image, offset = zephyr_image(args.binary.read_bytes(), args.entry), IMAGE_OFFSET
        else:
            image, offset = identity_image(args.mac), IDENTITY_OFFSET
        args.output.write_bytes(image)
    except (OSError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    print(f"{args.output}: {len(image)} bytes, for g1flash --data 0x{offset:X}:{args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
