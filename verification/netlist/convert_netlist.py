#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Makes the netlist that ISE's netgen writes fast enough to simulate, for use with cells.sv.

  convert_netlist.py <netlist.v> <output.v>

Wires, gates and LUTs become plain assignments, because Verilator takes minutes for so many instances. The other cells
stay, without their places on the chip, as each place would make a module of its own.
"""

import pathlib
import re
import sys

INSTANCE = re.compile(r"^  (X_\w+)\s+(?:#\(.*?\)\)\n  )?(\S+) *\(\n(.*?)^  \);\n", re.M | re.S)
# The function of the simple cells. A LUT's contents are its parameter INIT.
SIMPLE = {
    "X_BUF": "{I}", "X_OBUF": "{I}", "X_INV": "~{I}", "X_AND2": "{I0} & {I1}", "X_XOR2": "{I0} ^ {I1}",
    "X_MUX2": "{SEL} ? {IB} : {IA}", "X_ONE": "1'b1", "X_ZERO": "1'b0",
    "X_LUT4": "1'({INIT} >> {{{ADR3}, {ADR2}, {ADR1}, {ADR0}}})",
}


def convert(text: str) -> str:
    modes = set(re.findall(r'WRITE_MODE_[AB] \( "(\w+)"', text))
    if not modes <= {"READ_FIRST"}:
        sys.exit(f"error: cells.sv has no block RAM with {modes}")
    text = re.sub(r"^  initial \$sdf_annotate.*\n", "", text, flags=re.M)
    text = re.sub(r'\.LOC \( "[^"]*" \),?\s*', "", text)
    text = re.sub(r"#\(\s*\)\s*", "", re.sub(r",\s*\)\n", ")\n", text))
    understood = 0

    def simplify(m: re.Match[str]) -> str:
        nonlocal understood
        understood += 1
        if m[1] not in SIMPLE:
            return m[0]
        ports = dict(re.findall(r"^    \.(\w+)\s*\((.*?)\),?$", m[3], re.M | re.S))
        if init := re.search(r"\.INIT \( (\S+) \)", m[0]):
            ports["INIT"] = init[1]
        return f"  assign {ports['O']} = {SIMPLE[m[1]].format(**ports)};\n"

    instances = len(re.findall(r"^  X_\w+\s", text, re.M))
    text = INSTANCE.sub(simplify, text)
    if understood != instances or not instances:
        sys.exit(f"error: understood {understood} of {instances} cells")
    print(f"{instances} cells")
    return text


if __name__ == "__main__":
    source, output = map(pathlib.Path, sys.argv[1:])
    output.write_text(convert(source.read_text()))
