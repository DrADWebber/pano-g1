#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Find every path from one clock to another in the whole design, and check that each is safe.

Yosys flattens the design into gates and flip-flops, but keeps the synchronizers (prim_flop_2sync). Then:

- Data may only go from one clock to another through a synchronizer, or if CROSSINGS below says why not.
- A synchronizer's input must come straight from one flip-flop or pin, because logic can have glitches.
- A signal may only go into one synchronizer, because two could disagree.
- An asynchronous reset must come from the clock of the flip-flops that it resets.

This looks at the structure only. The protocols are proven in verification/formal.
"""

import argparse
import collections
import json
import os
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
BOXES = ["prim_ram_1r1w_2clk", "prim_ram_1r1rw", "prim_rom_2r", "prim_clk_gen", "prim_clk_buf", "prim_clk_fwd",
         "prim_flop_pad"]
SYNC = "prim_flop_2sync"
# Outputs of the clock cells, and the clock domain that they belong to. The 100 and 25 MHz clocks come from
# the same clock manager with a fixed phase, so ISE checks the paths between them.
CLOCKS = {"clk_100_o": "sys", "clk_25_o": "sys", "clk_24_o": "clk24"}

# Crossings without a synchronizer: from, to, and why it is safe. Each must exist, or it is an error.
ETH = r"u_user_ip\.u_soc\.u_eth\."
CROSSINGS = [
    (r"pin eth_rx(d|dv|er)_i", r"u_eth_mii_if\.rx_q", "comes with this clock from the Ethernet chip"),
    (r"pin sdram_dq_io", r"u_sdram_phy\.sample_q", "sampled in the middle of the word, see sdram_phy"),
    (r"pin spi_miso_i", r"u_user_ip\.u_soc\.u_spi\.shift_q", "the flash changes it on our clock, half a period away"),
    (r"pin usb_data_io", r"u_usb_host_if\.rdata_q", "read at the end of the strobe, after the chip's delay"),
    (ETH + r"mac_q", ETH + r"u_eth_rx\.unicast_q", "one register, and a wrong choice only affects one frame"),
    (ETH + r"rx_len_q", r"u_user_ip\.u_soc\.u_ahb_to_apb\.rdata_q", "stable from done until the CPU frees the buffer"),
    (r"u_user_ip\.u_soc\.dma_rdata", r"u_user_ip\.u_soc\.(u_ahb_to_apb\.rdata_q|u_dma\.(eth_low_q|prev_q|sum_q|"
     r"gen_buf\[1\]\.u_buf\.w_data_i))", "the receiver does not write a buffer that the CPU owns"),
    (ETH + r"tx_len_q", r"eth_tx|" + ETH + r"(u_eth_tx\.(cnt|crc|state)_q|u_tx_ram\.r_addr_i)",
     "stable while the transmitter is busy"),
    (ETH + r"tx_rdata", r"eth_tx|" + ETH + r"u_eth_tx\.crc_q", "the CPU does not write while the transmitter is busy"),
]


def netlist(files, options, folder, yosys):
    """Flatten the design, and return its top module."""
    folder.mkdir(parents=True, exist_ok=True)
    out = folder / "cdc.json"
    script = [
        f"read_slang --threads 1 --top pano_g1_top {options} "
        f"{' '.join(f'--blackboxed-module {b}' for b in [*BOXES, SYNC])} {' '.join(files)}",
        # No "hierarchy" here: it would cut the ports of the boxes to their default widths.
        "proc", "flatten", "opt -full", "memory_map", "opt",
        "techmap", "opt", f"write_json {out}",
    ]
    done = subprocess.run([yosys, "-q", "-l", str(folder / "cdc.log"), "-p", "; ".join(script)], cwd=ROOT,
                          capture_output=True, text=True, check=False)
    if done.returncode:
        sys.exit(f"error: Yosys failed: {(done.stdout + done.stderr)[-600:]}")
    if resized := re.findall(r"Resizing cell port[^\n]*", (folder / "cdc.log").read_text()):
        sys.exit(f"error: {resized[0]}")
    return json.loads(out.read_text())["modules"]["pano_g1_top"]


class Design:
    """The flat netlist, with the questions that the check asks about it."""

    def __init__(self, module):
        self.cells = module["cells"]
        self.driver = {}
        self.names = {}
        for name, info in module["ports"].items():
            if info["direction"] == "input":
                for i, bit in enumerate(info["bits"]):
                    self.driver[bit] = ("", name)
                    self.names[bit] = f"pin {name}" + (f"[{i}]" if len(info["bits"]) > 1 else "")
            elif info["direction"] == "inout":
                for i, bit in enumerate(info["bits"]):
                    self.names[bit] = f"pin {name}" + (f"[{i}]" if len(info["bits"]) > 1 else "")
        inouts = {b for p in module["ports"].values() if p["direction"] == "inout" for b in p["bits"]}
        for name, cell in self.cells.items():
            for port, bits in cell["connections"].items():
                if cell["port_directions"][port] == "output":
                    for bit in bits:
                        # The pin wins over the buffer that drives it, because others drive it too.
                        self.driver[bit] = ("", "") if bit in inouts else (name, port)
        for bit in inouts:
            self.driver[bit] = ("", "")
        for name, net in module["netnames"].items():
            if net.get("hide_name"):
                continue
            for i, bit in enumerate(net["bits"]):
                label = f"{name}[{i}]" if len(net["bits"]) > 1 else name
                # Registers have the names that end in _q. Otherwise the shortest is the clearest.
                old = self.names.get(bit)
                if old is None or (not old.startswith("pin ") and rank(label) < rank(old)):
                    self.names[bit] = label
        self.sources = {}

    def kind(self, cell):
        return re.sub(r"\$.*", "", self.cells[cell]["type"]) or self.cells[cell]["type"]

    def clock(self, bit):
        """The clock domain of a clock net."""
        cell, port = self.driver.get(bit, ("", ""))
        if not cell:
            return self.names.get(bit, f"net {bit}")
        kind = self.kind(cell)
        if kind == "prim_clk_gen":
            return CLOCKS[port]
        if kind == "prim_clk_buf":
            return self.clock(self.cells[cell]["connections"]["clk_i"][0]).removeprefix("pin ")
        if kind in ("$_NOT_", "$_BUF_"):
            return self.clock(self.cells[cell]["connections"]["A"][0])
        sys.exit(f"error: a clock comes from {kind} {cell}")

    def origin(self, bit):
        """The domain of a signal that starts here, or None if it is only logic."""
        cell, port = self.driver.get(bit, ("", ""))
        if not cell:
            # A pin. Anything else without a driver is a part of a memory that does not exist.
            name = self.names.get(bit, "")
            return base(name) if name.startswith("pin ") else "nothing"
        kind = self.kind(cell)
        pins = self.cells[cell]["connections"]
        if re.match(r"\$_\w*DFF", kind):
            return self.clock(pins["C"][0])
        if kind == "prim_ram_1r1w_2clk":
            write, read = self.clock(pins["clk_w_i"][0]), self.clock(pins["clk_r_i"][0])
            return read if write == read else f"RAM {write}"
        if kind == "prim_clk_gen":
            return "locked" if port == "locked_o" else None
        if kind == SYNC or kind in BOXES:
            return self.clock(pins["clk_i"][0])
        if re.match(r"\$_\w*LATCH", kind):
            sys.exit(f"error: {cell} is a latch")
        return None

    def direct(self, bit):
        """The start of a signal that has no logic but inverters, which have no glitches. Otherwise None."""
        while bit not in ("0", "1") and self.origin(bit) is None:
            cell = self.cells[self.driver[bit][0]]
            if cell["type"] not in ("$_NOT_", "$_BUF_"):
                return None
            bit = cell["connections"]["A"][0]
        return bit

    def cone(self, bit):
        """All starting points of the logic behind a net: {domain: one of its nets}."""
        if bit in ("0", "1", "x", "z"):
            return {}
        stack = [bit]
        while stack:
            this = stack[-1]
            if this in self.sources:
                stack.pop()
                continue
            domain = self.origin(this)
            if domain is not None:
                self.sources[this] = {(domain, this)}
                stack.pop()
                continue
            cell = self.cells[self.driver[this][0]]
            inputs = [b for p, bits in cell["connections"].items() if cell["port_directions"][p] == "input"
                      for b in bits if b not in ("0", "1", "x", "z")]
            if missing := [b for b in inputs if b not in self.sources]:
                stack += missing
                self.sources.setdefault("active", set())
                continue
            # One net per domain and register is enough, which keeps the sets small.
            found = {}
            for b in inputs:
                for d, net in self.sources[b]:
                    found.setdefault((d, base(self.names.get(net, "?"))), net)
            self.sources[this] = {(d, net) for (d, _), net in found.items()}
            stack.pop()
        return self.sources[bit]


def rank(name):
    return (not re.search(r"_n?q(\[|\.|$)", name), name.count("."), len(name), name)


def base(name):
    """The name of a register without its bit."""
    return re.sub(r"\[\d+\]$", "", name)


def sinks(design):
    """Every input that a clock samples: (cell, port, bit, domain)."""
    for name, cell in design.cells.items():
        kind = design.kind(name)
        pins = cell["connections"]
        if re.match(r"\$_\w*DFF", kind):
            domain = design.clock(pins["C"][0])
            asynchronous = not kind.startswith("$_S")
            for port in "DER":
                for bit in pins.get(port, []):
                    yield name, "reset" if port == "R" and asynchronous else port, bit, domain
        elif kind == SYNC:
            domain = design.clock(pins["clk_i"][0])
            for port in ("d_i", "rst_ni"):
                for bit in pins[port]:
                    yield name, "sync" if port == "d_i" else "syncreset", bit, domain
        elif kind == "prim_ram_1r1w_2clk":
            for port, clock in (("w_en_i", "clk_w_i"), ("w_addr_i", "clk_w_i"), ("w_data_i", "clk_w_i"),
                                ("r_en_i", "clk_r_i"), ("r_addr_i", "clk_r_i")):
                for bit in pins[port]:
                    yield name, port, bit, design.clock(pins[clock][0])
        elif kind in BOXES and not kind.startswith("prim_clk"):
            for port, bits in pins.items():
                if cell["port_directions"][port] == "input" and not port.startswith("clk"):
                    for bit in bits:
                        yield name, port, bit, design.clock(pins["clk_i"][0])


def check(design):
    """Returns the errors, and what was found."""
    errors, found, used = [], collections.Counter(), set()
    into_sync = collections.defaultdict(set)
    crossings = {}
    for cell, port, bit, domain in sinks(design):
        if port in ("sync", "syncreset"):
            if bit in ("0", "1"):
                continue
            pins = design.cells[cell]["connections"]
            if port == "syncreset":
                # A reset synchronizer has a constant input, and may be reset from anywhere.
                if set(pins["d_i"]) <= {"0", "1"}:
                    found["reset synchronizers"] += 1
                    continue
                foreign = [(d, n) for d, n in design.cone(bit) if d != domain]
                errors += [f"{cell}: its reset comes from {design.names.get(n)} in {d}" for d, n in foreign]
                continue
            start = design.direct(bit)
            if start is None:
                errors.append(f"{cell}: logic in front of it, from "
                              f"{', '.join(sorted(design.names.get(n, '?') for _, n in design.cone(bit)))}")
                continue
            found["synchronized signals"] += 1
            into_sync[start, domain].add(cell)
            continue
        for source, net in design.cone(bit):
            if source in (domain, "nothing"):
                continue
            name = design.names.get(net, f"net {net}")
            target = f"{cell}.{port}"
            outputs = design.cells[cell]["connections"].get("Q")
            if outputs:
                target = design.names.get(outputs[0], cell) + (" (reset)" if port == "reset" else "")
            crossings.setdefault((base(name), source, base(target), domain), port)
    for (bit, domain), cells in into_sync.items():
        if len(cells) > 1:
            errors.append(f"{design.names.get(bit)} goes into {len(cells)} synchronizers of {domain}")
    for name, source, target, domain in sorted(crossings):
        for i, (left, right, _) in enumerate(CROSSINGS):
            if re.fullmatch(left, name) and re.fullmatch(right, target):
                used.add(i)
                found["listed crossings"] += 1
                break
        else:
            errors.append(f"{name} ({source}) goes to {target} ({domain}) without a synchronizer")
    errors += [f"the crossing {left} -> {right} is listed, but does not exist"
               for i, (left, right, _) in enumerate(CROSSINGS) if i not in used]
    return errors, found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--machine", type=int, default=0, help="number of the machine in the image")
    parser.add_argument("--build", type=pathlib.Path, default=pathlib.Path(os.environ.get("BUILD", ROOT / "build")))
    parser.add_argument("--netlist", type=pathlib.Path, help="use the cdc.json of an earlier run")
    args = parser.parse_args()
    if args.netlist:
        module = json.loads(args.netlist.read_text())["modules"]["pano_g1_top"]
    else:
        lists = [f"-f filelist/{name}.f" for name in ("hazard3", "pano_soc", "prim_generic", "pano_g1_top")]
        suite = os.environ.get("OSS_CAD_SUITE")
        module = netlist(lists, f"-G Machine={args.machine}", args.build / f"cdc_{args.machine}",
                         f"{suite}/bin/yosys" if suite else "yosys")
    errors, found = check(Design(module))
    for error in errors:
        print(f"error: {error}")
    print("RESULT " + ", ".join(f"{count} {what}" for what, count in sorted(found.items())) +
          f", {len(errors)} errors")
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
