#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check the netlist from Yosys: no latches, nothing the XC3S1600E does not have enough of, and registers
that can be placed at the SDRAM pins."""

import collections
import json
import re
import sys

LIMITS = {"LUTs": 29504, "flip-flops": 29504, "block RAMs": 36, "multipliers": 36}
KINDS = (("LUTs", r"LUT\d"), ("flip-flops", r"FD\w*"), ("block RAMs", r"RAMB\w+"),
         ("multipliers", r"MULT\w+"), ("latches", r"LD\w*|\$_D?LATCH\w*"))


def check_pins(module):
    """The problems of the SDRAM pins. A register can only be placed at its pin if it drives nothing else.
    An input register must be fed straight from the pin."""
    drivers, users = {}, collections.defaultdict(list)
    for name, cell in module["cells"].items():
        for pin, bits in cell["connections"].items():
            for bit in bits:
                users[bit].append((name, pin))
                if cell["port_directions"][pin] == "output":
                    drivers[bit] = name
    errors, checked = [], 0
    for port, info in module["ports"].items():
        if not port.startswith("sdram_"):
            continue
        for bit in info["bits"]:
            buffers = [module["cells"][name] for name, _ in users[bit]]
            if len(buffers) != 1 or buffers[0]["type"] not in ("OBUF", "IOBUF"):
                errors.append(f"{port} has no simple pin buffer")
                continue
            checked += 1
            pins = buffers[0]["connections"]
            for pin in {"I", "T"} & set(pins):
                source = pins[pin][0]
                if source in ("0", "1"):
                    continue
                kind = module["cells"][drivers[source]]["type"] if source in drivers else "nothing"
                if not kind.startswith("FD") or len(users[source]) != 2:
                    errors.append(f"{port}: its {'data' if pin == 'I' else 'release'} comes from {kind} with "
                                  f"{len(users[source]) - 1} loads, not from a register of its own")
            if port.startswith("sdram_dq_io"):
                loads = [module["cells"][n]["type"] + "." + p for n, p in users[pins["O"][0]] if p != "O"]
                if len(loads) != 1 or not re.fullmatch(r"FD\w*\.D", loads[0]):
                    errors.append(f"{port}: its input goes to {loads}, not to one register")
    if checked != 60:
        errors.append(f"{checked} SDRAM pins instead of 60")
    return errors


def main():
    counts = collections.Counter()
    with open(sys.argv[1], encoding="utf-8") as report:
        for number, cell in re.findall(r"^ +(\d+) +(\S+)$", report.read(), re.M):
            for kind, pattern in KINDS:
                if re.fullmatch(pattern, cell):
                    counts[kind] += int(number)
    if not all(counts[kind] for kind in LIMITS):
        print("error: the report has no cell counts")
        return 1
    errors = [f"too many {kind}" for kind, limit in LIMITS.items() if counts[kind] > limit]
    if counts["latches"]:
        errors.append(f"{counts['latches']} latches")
    with open(sys.argv[2], encoding="utf-8") as netlist:
        errors += check_pins(json.load(netlist)["modules"]["pano_g1_top"])
    for error in errors:
        print(f"error: {error}")
    print("RESULT " + ", ".join(f"{counts[kind]} of {limit} {kind}" for kind, limit in LIMITS.items()))
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
