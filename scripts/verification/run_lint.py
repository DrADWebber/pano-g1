#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Lint every configuration of the RTL with Verilator and slang. Any warning is a failure.

The whole chip is checked with the simulation cells and the Xilinx cells. Each block with parameters is
also checked on its own at other sizes, because some mistakes only show at one of them.
"""

import argparse
import concurrent.futures
import pathlib
import shlex
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
WAIVERS = "verification/lint/pano_g1.vlt"
CELLS = "verification/lint/xilinx_cells.sv"
CHIP = ["hazard3", "pano_soc", "pano_g1_top"]

# "unique case" with a default is the lowRISC style. Some casts only do something at other sizes.
# Hazard3 is unmodified, so its style is not checked.
SLANG_FLAGS = ["-Wextra", "-Wpedantic", "-Wno-case-redundant-default", "--suppress-warnings",
               "rtl/vendor/...", "-Wno-useless-cast", "-Werror"]

# (top module, simulation or Xilinx cells, parameters)
CONFIGS = [
    ("pano_g1_top", "prim_generic", {}),
    ("pano_g1_top", "prim_xilinx_s3e", {"RomInitFile": '"loader.hex"'}),
    ("pano_g1_top", "prim_xilinx_s3e",
     {"RomInitFile": '"loader.hex"', "RamBytes": 4096, "RstHoldCycles": 1, "RstWaitCycles": 1}),
    ("pano_g1_top", "prim_generic", {"Machine": 1}),
    ("pano_g1_top", "prim_xilinx_s3e", {"RomInitFile": '"loader.hex"', "Machine": 1}),
    ("pano_soc", "prim_generic", {"RamBytes": 256 * 1024}),
    ("prim_fifo_sync", "prim_generic", {"Depth": 2, "Width": 1}),
    ("prim_fifo_sync", "prim_generic", {"Depth": 4}),
    ("prim_fifo_sync", "prim_generic", {"Depth": 64, "Width": 11}),
    ("prim_flop_2sync", "prim_generic", {"Width": 4}),
    ("ahb_cache", "prim_generic", {"SizeBytes": 1024, "Writable": 1}),
    ("ahb_cache", "prim_generic", {"QueueDepth": 2, "Writable": 1}),
    ("ahb_cache", "prim_xilinx_s3e", {"SizeBytes": 16384}),
    ("ahb_cache", "prim_generic", {"SizeBytes": 1024, "Writable": 1, "Snooping": 1}),
    ("apb_dma", "prim_generic", {"SegBytes": 256, "MaxBlocks": 8}),
    ("apb_disp", "prim_generic", {"NumBlocks": 8}),
    ("sdram_ctrl", "prim_generic", {"NumPorts": 1}),
    ("sdram_ctrl", "prim_generic", {"NumPorts": 5}),
    ("ahb_ram", "prim_generic", {"Depth": 2}),
    ("ahb_ram", "prim_generic", {"Depth": 65536}),
    ("ahb_rom", "prim_generic", {"Depth": 256}),
    ("ahb_demux", "prim_generic", {"NumDev": 1}),
    ("ahb_demux", "prim_generic", {"NumDev": 5}),
    ("cpu_65xx", "prim_generic", {"Cmos": 0}),
    ("cpu_65xx", "prim_generic", {"Cmos": 1}),
    ("cpu_65xx", "prim_generic", {"Cmos": 0, "Bcd": 0}),
    ("cpu_z80", "prim_generic", {}),
    ("lynx_core", "prim_generic", {}),
    ("c64_core", "prim_generic", {}),
    ("nes_core", "prim_generic", {}),
    ("sms_core", "prim_generic", {}),
    ("zx_core", "prim_generic", {}),
    ("prim_ram_1r1rw", "prim_xilinx_s3e", {"Depth": 512}),
    ("prim_ram_1r1w_2clk", "prim_xilinx_s3e", {"Depth": 512}),
]


def sources(cells):
    lists = [arg for name in (*CHIP, cells) for arg in ("-f", f"filelist/{name}.f")]
    return lists + ([CELLS] if cells == "prim_xilinx_s3e" else [])


def verilator(top, cells, parameters):
    command = ["verilator", "--lint-only", "-Wall", "-Wno-MULTITOP", "--top-module", top, WAIVERS,
               *(f"-G{k}={v}" for k, v in parameters.items()), *sources(cells)]
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, check=False)
    return done.returncode, done.stdout + done.stderr


def slang(top, cells, parameters):
    extra = ["-f", "filelist/sva.f"] if top == "pano_g1_top" else []
    command = [sys.executable, __file__, "--slang", *SLANG_FLAGS, "--top", top,
               *(f"-G{k}={v}" for k, v in parameters.items()), *sources(cells), *extra]
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, check=False)
    return done.returncode, done.stdout + done.stderr


def run_slang(arguments):
    """slang's own command line. Its Python package does not install a program."""
    from pyslang.driver import Driver
    driver = Driver()
    driver.addStandardArgs()
    good = (driver.parseCommandLine(shlex.join(["slang", *arguments])) and driver.processOptions()
            and driver.parseAllSources())
    return 0 if good and driver.runFullCompilation() else 1


def main():
    if sys.argv[1:2] == ["--slang"]:
        return run_slang(sys.argv[2:])
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tool", choices=["verilator", "slang"])
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    check = {"verilator": verilator, "slang": slang}[args.tool]
    passed = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for config, (code, log) in zip(CONFIGS, pool.map(lambda c: check(*c), CONFIGS), strict=True):
            passed += code == 0
            if code:
                print(f"FAIL {config[0]} with {config[1]} {config[2]}\n{log}")
    print(f"RESULT {passed} of {len(CONFIGS)} configurations")
    return passed != len(CONFIGS)


if __name__ == "__main__":
    sys.exit(main())
