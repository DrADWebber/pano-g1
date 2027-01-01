#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Checks what the input sample printed for the keyboard and the gamepads in verification/sim/usb_devices.h."""

import sys

EXPECTED = """
pads 0000 0000 keys 04.
pads 0000 0000 keys 04 2c e1.
pads 0000 0000 keys 1d 1e 27 4f 52 65 e4 e5 e6 e7.
pads 0000 0000 keys.
pads 0000 0000 keys 1a.
pads 0000 0000 keys.
pads 0011 0000 keys.
pads 0888 0000 keys.
pads 0305 0000 keys.
pads 0000 0000 keys.
pads 0000 0010 keys.
pads 0000 0006 keys.
pads 0000 000a keys.
pads 0000 0800 keys.
""".split("\n")[1:-1]

with open(sys.argv[1], encoding="utf-8", errors="replace") as log:
    seen = [line.strip().removeprefix("held: ") for line in log if line.startswith("held: ")]
if seen != EXPECTED:
    for number, (is_, should) in enumerate(zip(seen + ["nothing"] * len(EXPECTED), EXPECTED, strict=False)):
        if is_ != should:
            sys.exit(f"FAIL input/change{number}: {is_}, not {should}")
    sys.exit(f"FAIL input/changes: {len(seen)}, not {len(EXPECTED)}")
print(f"RESULT {len(seen)} changes of keys and buttons")
