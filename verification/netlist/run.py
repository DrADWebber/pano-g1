#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Start the placed and routed design in simulation, and check the file that goes into the flash. See tb_netlist.sv.

  run.py <folder of an ISE build> <work folder>

Only this test covers what Yosys and ISE made of the design, and our wrappers for the cells of the FPGA.
"""

import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts/tools"), str(ROOT / "scripts/tools/g1flash")]
from bitstream import strip_bit_header, validate  # noqa: E402
from make_image import IDENTITY_OFFSET, IMAGE_OFFSET, identity_image, zephyr_image  # noqa: E402

MAC = "00:1c:02:12:34:56"
SOURCES = ["netlist/cells.sv", "models/lpddr_pins.sv", "models/spi_flash.sv", "models/phy_mdio.sv",
           "netlist/tb_netlist.sv"]


def step(name: str, command: list, folder: pathlib.Path) -> str:
    done = subprocess.run([str(c) for c in command], cwd=folder, capture_output=True, text=True, check=False,
                          stdin=subprocess.DEVNULL)
    log = done.stdout + done.stderr
    (folder / f"{name}.log").write_text(log)
    if done.returncode:
        sys.exit(f"error: {name} failed, see {folder}/{name}.log\n" + "\n".join(log.splitlines()[-10:]))
    return log


def check_flash_file(work: pathlib.Path) -> None:
    """What g1flash writes must be what ISE's own tool would put into an SPI flash."""
    step("promgen", [ROOT / "scripts/tools/ise/ise.sh", "promgen", "-spi", "-p", "bin", "-s", "1024", "-u", "0",
                     "pano_g1_top.bit", "-o", "prom.bin", "-w"], work)
    ours = strip_bit_header((work / "pano_g1_top.bit").read_bytes())
    validate(ours)
    if ours != (work / "prom.bin").read_bytes() or len(ours) > IMAGE_OFFSET:
        sys.exit("FAIL flash file: it is not what promgen makes")
    print(f"flash file: {len(ours)} bytes, the same as from promgen")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ise", type=pathlib.Path)
    parser.add_argument("work", type=pathlib.Path)
    args = parser.parse_args()
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    for file in ("pano_g1_top.ncd", "pano_g1_top.pcf", "pano_g1_top.bit"):
        shutil.copy(args.ise / file, work)
    check_flash_file(work)
    step("netgen", [ROOT / "scripts/tools/ise/ise.sh", "netgen", "-intstyle", "silent", "-sim", "-ofmt", "verilog",
                    "-w", "-pcf", "pano_g1_top.pcf", "pano_g1_top.ncd", "routed.v"], work)
    print(step("convert", [sys.executable, ROOT / "verification/netlist/convert_netlist.py", "routed.v", "netlist.v"],
               work).strip())
    shutil.rmtree(work / "sim", ignore_errors=True)
    step("build", ["verilator", "--binary", "--timing", "-j", os.environ.get("JOBS", "4"), "-O3", "-Wno-fatal",
                   "-Wno-lint", "-Wno-style", "-Wno-MULTIDRIVEN", *(ROOT / "verification" / s for s in SOURCES),
                   "netlist.v", "--top-module", "tb_netlist", "--Mdir", "sim", "-CFLAGS", "-O1", "-o", "sim"], work)

    # Not a real program. The loader only has to copy it and find the check sum correct.
    flash = bytearray(b"\xff" * (1 << 20))
    for offset, part in ((IMAGE_OFFSET, zephyr_image(bytes(i * 37 + i // 256 * 11 & 0xFF for i in range(3000)))),
                         (IDENTITY_OFFSET, identity_image(MAC))):
        flash[offset:offset + len(part)] = part
    (work / "flash.bin").write_bytes(flash)
    log = step("run", ["sim/sim", "+flash=flash.bin"], work)
    lines = [line for line in log.splitlines() if line.startswith(("[", "RESULT")) and " MDIO clocks" not in line]
    print("\n".join(line for line in lines if not re.fullmatch(r"\[\d+ us\] ?", line)))
    wanted = ["Pano G1 loader", f"mac {MAC.replace(':', '')}", "image ok", "DHCP discover", "DHCP request",
              "RESULT 0 errors"]
    if missing := [w for w in wanted if w not in log]:
        print(f"FAIL netlist: no {', no '.join(missing)}")
        return 1
    print("PASS netlist")
    return 0


if __name__ == "__main__":
    sys.exit(main())
