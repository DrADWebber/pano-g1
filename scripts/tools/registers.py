#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Write docs/spec/registers.md from docs/spec/pano_soc.rdl, or check it with --check.

Both also compare the addresses with the copies in the RTL, the loader and Zephyr's device tree.
"""

import argparse
import pathlib
import re
import sys

from systemrdl import RDLCompiler
from systemrdl.node import AddrmapNode, MemNode

ROOT = pathlib.Path(__file__).resolve().parents[2]
RDL, DOC = ROOT / "docs/spec/pano_soc.rdl", ROOT / "docs/spec/registers.md"
LOADER_NAMES = {"TWCSR0": "CSR0", "MWR": "WIDTH", "DATA": "OUT", "DATA2": "IN", "MTIMEH": "MTIME_HI",
                "MTIME": "MTIME_LO"}


def load():
    rdl = RDLCompiler()
    rdl.compile_file(str(RDL))
    return rdl.elaborate("pano_soc").top


def access(field):
    if field.get_property("onwrite"):
        return "read, write 1 to clear"
    return {"rw": "read, write", "r": "read", "w": "write"}[field.get_property("sw").name]


def document(top):
    lines = ["# Registers", "", "Written by `make registers` from [pano_soc.rdl](pano_soc.rdl). Do not edit by hand.",
             "", "Bits that are not listed read as zero and ignore writes. Unless noted, a write replaces the",
             "whole field.", ""]
    for block in top.children():
        lines += [f"## {block.get_property('name')}", "", f"Base address `0x{block.absolute_address:08X}`. "
                  f"{block.get_property('desc')}", ""]
        if isinstance(block, MemNode):
            continue
        lines += ["| Offset | Register | Bits | Field | Access | Reset | Meaning |", "|---|---|---|---|---|---|---|"]
        for reg in block.registers():
            first = f"`0x{reg.address_offset:02X}` | {reg.inst_name}: {reg.get_property('name')}"
            for field in reg.fields():
                bits = str(field.low) if field.low == field.high else f"{field.high}:{field.low}"
                reset = field.get_property("reset")
                lines.append(f"| {first} | {bits} | {field.inst_name} | {access(field)} | "
                             f"{'' if reset is None else hex(reset) if reset > 9 else reset} | "
                             f"{field.get_property('desc') or ''} |")
                first = " | "
        lines.append("")
    return "\n".join(lines)


def address_errors(top):
    """Differences between the RDL and the other copies of the addresses."""
    package = (ROOT / "rtl/soc/pano_soc_pkg.sv").read_text()
    base = int(re.search(r"ApbBase = 32'h([0-9A-F_]+)", package)[1].replace("_", ""), 16)
    devices = {name.lower(): base + 0x1000 * int(i)
               for name, i in re.findall(r"\bApb(\w+)\s*= (\d+)", package) if name != "Dev"}
    loader = {name: int(value, 16) for name, value in re.findall(
        r"#define (\w+) +(?:REG\()?0x([0-9A-F]{8})", (ROOT / "sw/loader/soc.h").read_text())}
    tree = "".join(p.read_text() for p in (ROOT / "sw/zephyr").rglob("*.dtsi"))
    nodes = {int(a, 16) for a in re.findall(r"@(4000[0-9a-f]{4}) \{", tree)}
    known = {}
    for block in top.children():
        name, address = block.inst_name, block.absolute_address
        # A memory can share the 4 KB of a block: disp_palette belongs to disp.
        device = devices.get(name.replace("_", ""), devices.get(name.split("_")[0], 0) + address % 0x1000)
        if device != address:
            yield f"{name}: 0x{address:08X} is not its address in pano_soc_pkg.sv"
        if isinstance(block, AddrmapNode):
            if name != "eth" and address not in nodes:
                yield f"{name}: 0x{address:08X} is not in the device tree"
            for reg in block.registers():
                short = LOADER_NAMES.get(reg.inst_name, reg.inst_name)
                known[short if short.startswith("MTIME") else f"{name}_{short}".upper()] = reg.absolute_address
        else:
            known[name.upper()] = address
    known["UART_DLM"] = known["UART_IER"]
    for name, address in loader.items():
        if known.get(name) != address:
            yield f"soc.h: {name} is 0x{address:08X}, which the RDL does not have"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="fail if the document is out of date")
    args = parser.parse_args()
    top = load()
    errors = list(address_errors(top))
    if args.check:
        if not DOC.is_file() or DOC.read_text() != document(top):
            errors.append("docs/spec/registers.md is out of date; run make registers")
    else:
        DOC.write_text(document(top))
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
