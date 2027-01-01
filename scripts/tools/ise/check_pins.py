#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check that ISE put every signal on the pin in the constraints: check_pins.py <file.ucf> <file_pad.csv>"""

import csv
import re
import sys


def main():
    with open(sys.argv[1], encoding="utf-8") as source:
        text = re.sub(r"#.*", "", source.read())
    want = {pin: (name, standard) for name, pin, standard in
            re.findall(r'NET\s+"([^"]+)"\s+LOC\s*=\s*(\w+)\s*\|\s*IOSTANDARD\s*=\s*(\w+)', text)}
    got = {}
    with open(sys.argv[2], encoding="utf-8", errors="replace") as report:
        for row in csv.reader(report):
            # Pin number, signal name, pin usage, pin name, direction, I/O standard, ...
            if len(row) > 5 and re.fullmatch(r"[A-Z]{1,2}\d{1,2}", row[0].strip()) and row[1].strip():
                got[row[0].strip()] = (row[1].strip(), row[5].strip())
    # ISE leaves out signals that the design does not use.
    used = {name for name, _ in got.values()}
    unused = [name for name, _ in want.values() if name not in used]
    want = {pin: signal for pin, signal in want.items() if signal[0] in used}
    errors = [f"{pin}: {got.get(pin, 'nothing')} instead of {want.get(pin, 'nothing')}"
              for pin in sorted(want.keys() | got.keys()) if want.get(pin) != got.get(pin)]
    for error in errors:
        print(f"error: {error}")
    print(f"Pins: {len(want)} checked, {len(errors)} wrong, not used by the design: {', '.join(unused) or 'none'}")
    return bool(errors) or not want


if __name__ == "__main__":
    sys.exit(main())
