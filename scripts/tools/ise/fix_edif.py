#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Adapt a Yosys EDIF netlist for ISE: fix_edif.py <in.edf> <out.edf>

ISE expects the parity pins of block RAMs as buses, even when they are one bit wide.
"""

import re
import sys

PARITY = r"D[IO]P[AB]?"


def main():
    with open(sys.argv[1], encoding="utf-8") as source:
        lines = source.read().splitlines(keepends=True)

    # The library: one-bit parity ports become buses.
    narrow = {}         # cell -> its one-bit parity pins
    cell = ""
    for i, line in enumerate(lines):
        if m := re.match(r"    \(cell (?:\(rename )?(\S+)", line):
            cell = m[1]
        elif cell.startswith("RAMB16_") and (m := re.match(rf"\s+\(port ({PARITY}) \(direction", line)):
            narrow.setdefault(cell, set()).add(m[1])
            lines[i] = line.replace(f"(port {m[1]} ", f'(port (array (rename {m[1]} "{m[1]}[0:0]") 1) ')

    # The design: connections to those pins name the only member of the bus.
    kinds, name = {}, ""
    for line in lines:
        if m := re.match(r"\s+\(instance (?:\(rename )?(\S+)", line):
            name = m[1]
        elif name and (m := re.search(r"\(cellRef (\S+)", line)):
            kinds[name], name = m[1], ""
    for i, line in enumerate(lines):
        m = re.search(rf"\(portRef ({PARITY}) \(instanceRef (\w+)\)\)", line)
        if m and m[1] in narrow.get(kinds.get(m[2], ""), ()):
            lines[i] = line.replace(f"(portRef {m[1]} ", f"(portRef (member {m[1]} 0) ")

    with open(sys.argv[2], "w", encoding="utf-8") as result:
        result.writelines(lines)


if __name__ == "__main__":
    main()
