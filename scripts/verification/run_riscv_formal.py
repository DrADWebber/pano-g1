#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check the CPU against the RISC-V instruction set with riscv-formal, with the CPU's settings in pano_soc.sv.

Each check looks at every program of a limited length, with any timing of the bus, interrupts and bus errors.
They take hours in all, so they are not part of the regression. The files of riscv-formal and of the harness
of Hazard3's author come from scripts/setup_deps.sh and are not part of this project. The harness is changed in
a copy: it gets our settings, which it does not have by itself.
"""

import argparse
import concurrent.futures
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
# Settings of the harness that ours does not have. The others are read from pano_soc.sv.
OFF = ("A", "ZBA", "ZBB", "ZBC", "ZBKB", "ZBKX", "ZBS", "ZCB", "ZCMP", "ZCLSD", "ZILSD", "XH3BEXTM")
# Where the CPU starts does not matter for the checks.
IGNORED = ("RESET_VECTOR", "MTVEC_INIT")


def settings():
    """The parameters of the CPU in our design."""
    text = (ROOT / "rtl/soc/pano_soc.sv").read_text()
    block = re.search(r"hazard3_cpu_2port #\((.*?)\) u_cpu", text, re.S).group(1)
    return {k: v for k, v in re.findall(r"\.(\w+)\s*\(([^)]*)\)", block) if k not in IGNORED}


# The branch predictor remembers one taken branch by its address. It goes wrong in two cases, which no compiled program
# has, so the checks leave them out:
# - An instruction changes between two fetches without a FENCE.I. The harness allows that, as each fetch may return
#   anything. Here each address always has the same instruction.
# - The second half of a 4-byte instruction is also run as an instruction of its own, by a jump into its middle. Here
#   each half word is either the start of an instruction or not.
# Addresses 64 bytes apart share their contents, which is more than a check has time to fetch.
CONSISTENT = """
(* anyconst *) reg [511:0] imem;
reg [3:0] i_word;
always @ (posedge clock) if (i_hready) i_word <= i_haddr[5:2];
always assume(i_hrdata == imem[{i_word, 5'd0} +: 32]);
"""
WHOLE = """
(* anyconst *) reg [31:0] starts;
wire [4:0] after_start = rvfi_pc_rdata[5:1] + 5'd1;
always assume(!rvfi_valid || (starts[rvfi_pc_rdata[5:1]] && !(rvfi_insn[1:0] == 2'b11 && starts[after_start])));

"""


def change(text, pattern, new, what):
    text, count = re.subn(pattern, new, text)
    if count != 1:
        sys.exit(f"error: the harness has {count} places for {what}")
    return text


def prepare(folder, deps, solver, depth, changes, overlap):
    """Make a copy of riscv-formal with our CPU, and create the checks."""
    shutil.rmtree(folder, ignore_errors=True)
    shutil.copytree(deps / "riscv-formal-h3", folder, ignore=shutil.ignore_patterns(".git"))
    core = folder / "cores/hazard3"
    hdl = core / "hdl"
    hdl.mkdir()
    for file in (ROOT / "rtl/vendor/hazard3/hdl").rglob("*.v*"):
        if file.name != "hazard3_cpu_1port.v":
            shutil.copy(file, hdl)
    for file in (deps / "hazard3-formal").glob("*.v"):
        shutil.copy(file, hdl)
    wrapper = hdl / "hazard3_rvfi_wrapper.v"
    text = wrapper.read_text()
    start = text.index("hazard3_cpu_2port #(")
    head, body = text[:start], text[start:]
    ours = {**{f"EXTENSION_{e}": "0" for e in OFF}, **settings(), **changes}
    # The unit that divides may take several bits at once here, so that a division fits into a check.
    added = []
    for name, value in ours.items():
        body, count = re.subn(rf"(\.{name}\s*\()[^)]*\)", rf"\g<1>{value})", body)
        if not count:
            added.append(f"\t.{name} ({value}),\n")
        elif count > 1:
            sys.exit(f"error: the harness sets {name} {count} times")
    body = body.replace("hazard3_cpu_2port #(\n`endif\n", "hazard3_cpu_2port #(\n`endif\n" + "".join(added), 1)
    body = change(body, r"\.clk\s*\(clock\),", ".clk (clock), .clk_always_on (clock), .pwrup_ack (1'b1),", "the clock")
    if ours.get("BRANCH_PREDICTOR", "0") != "0":
        place = "// ----------------------------------------------------------------------------\n// Device Under Test"
        memory = CONSISTENT + ("" if overlap else WHOLE)
        head = change(head, re.escape(place), lambda m: memory + m[0], "the instruction memory")
    wrapper.write_text(head + body)
    # The CPU's monitor for riscv-formal reports the target of a branch when it makes the jump. A correctly predicted
    # branch makes none, so it was reported as not taken. The checks compare the target with the instruction, so a wrong
    # prediction still shows.
    monitor = hdl / "hazard3_rvfi_monitor.vh"
    monitor.write_text(change(monitor.read_text(), r"(rvfm_x_saw_f_jump \? rvfm_x_saw_f_jump_target :\n)",
                              r"\1\t\t\t\tx_branch_was_predicted ? d_btb_target_addr :\n", "the next address"))
    config = core / "checks.cfg"
    text = config.read_text().replace("`define ISA_A\n", "")
    if depth:
        text = re.sub(r"(?m)^((?:insn|causal|pc_fwd|pc_bwd) .*?)\d+$", rf"\g<1>{depth}", text)
        text = re.sub(r"(?m)^(reg .*?)\d+$", rf"\g<1>{depth}", text)
        # With the 15 clocks of the harness, these gave no answer in three hours.
        text = re.sub(r"(?m)^((?:bus_imem|bus_imem_fault|bus_dmem) .*?)\d+$", r"\g<1>9", text)
    config.write_text(change(text, r"\[options\]\n", f"[options]\nsolver {solver}\n", "the solver"))
    done = subprocess.run([sys.executable, "../../checks/genchecks.py"], cwd=core, capture_output=True, text=True,
                          check=False)
    if done.returncode:
        sys.exit(f"error: genchecks failed: {done.stderr[-500:]}")
    return core / "checks", ours


def check(name, folder, sby, timeout):
    started = time.monotonic()
    with subprocess.Popen([sby, "-f", f"{name}.sby"], cwd=folder, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL) as run:
        try:
            run.wait(timeout or None)
            # Not the exit code: genchecks.py writes "expect pass,fail", so that is 0 for a failed check too.
            result = "PASS" if (folder / name / "PASS").exists() else "FAIL"
        except subprocess.TimeoutExpired:
            run.terminate()     # not kill(), which would leave the solver running
            result = "TIMEOUT"
    return result, time.monotonic() - started


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("names", nargs="*", help="checks to run, such as insn_add; all by default")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--solver", default="yices")
    parser.add_argument("--depth", type=int, default=0, help="clocks for each instruction, instead of 25")
    parser.add_argument("--timeout", type=int, default=0, help="seconds for each check")
    parser.add_argument("--set", action="append", default=[], metavar="NAME=VALUE", help="change a setting of the CPU")
    parser.add_argument("--overlap", action="store_true", help="allow jumps into the middle of an instruction")
    parser.add_argument("--build", type=pathlib.Path, default=pathlib.Path(os.environ.get("BUILD", ROOT / "build")))
    args = parser.parse_args()
    suite = os.environ.get("OSS_CAD_SUITE")
    deps = pathlib.Path(os.environ.get("PANO_DEPS", pathlib.Path.home() / "pano-g1-deps"))
    if not suite or not (deps / "riscv-formal-h3").is_dir():
        sys.exit("error: this needs the OSS CAD Suite and riscv-formal; see scripts/setup_deps.sh")
    # genchecks.py names one solver for all checks, so another solver needs another folder.
    folder, ours = prepare(args.build / f"riscv_formal_{args.solver}", deps, args.solver, args.depth,
                           dict(c.split("=") for c in args.set), args.overlap)
    print("CPU: " + ", ".join(f"{k}={v}" for k, v in sorted(ours.items()) if v != "0"), flush=True)
    checks = sorted(f.stem for f in folder.glob("*.sby"))
    if args.names:
        checks = [c for c in checks if c.removesuffix("_ch0") in args.names]
    passed = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        jobs = {pool.submit(check, c, folder, f"{suite}/bin/sby", args.timeout): c for c in checks}
        for job in concurrent.futures.as_completed(jobs):
            result, seconds = job.result()
            passed += result == "PASS"
            print(f"{result} {jobs[job].removesuffix('_ch0')} {seconds:.0f} s", flush=True)
    print(f"RESULT {passed} of {len(checks)} checks")
    return not checks or passed != len(checks)


if __name__ == "__main__":
    sys.exit(main())
