#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Prove properties of single blocks with SymbiYosys. The properties are in verification/formal.

Most proofs hold for any length of time. A bounded one holds for a number of clocks after reset.
Each proof also has a "cover" run, which shows that the interesting cases can happen at all.

The engines come from the OSS CAD Suite, whose folder is in OSS_CAD_SUITE. Without it, only the proofs that
Z3 can do are run.
"""

import argparse
import concurrent.futures
import contextlib
import dataclasses
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
SUITE = pathlib.Path(os.environ["OSS_CAD_SUITE"]) if os.environ.get("OSS_CAD_SUITE") else None
PACKAGES = ["rtl/top/pano_g1_pkg.sv", "rtl/soc/pano_soc_pkg.sv", "rtl/soc/eth_pkg.sv"]


@dataclasses.dataclass
class Proof:
    name: str
    files: list
    depth: int = 4          # steps to check, and the length of the induction
    engine: str = "smtbmc"  # for the proof; "smtbmc" alone takes the best solver there is
    bounded: bool = False   # check only the first "depth" steps
    cover: int = 20         # steps in which the cover points must be reached
    clocks: bool = False    # unrelated clocks: a step is any change of either clock
    parameters: dict = dataclasses.field(default_factory=dict)
    top: str = ""           # fv_<name> if empty
    defines: tuple = ()
    slow: bool = False      # takes over ten minutes, so it only runs with --slow or by its name

    def needs_suite(self):
        return self.engine not in ("smtbmc", "smtbmc z3")


RIC3 = "aiger rIC3"       # finds the helping properties itself, which induction would need from us

# Clocks for the proofs of the copy engine that need more than 80, or cannot reach them
DMA_CLOCKS = {"from_eth": 108, "sum_from_eth": 108, "copy_waits": 64, "to_eth_waits": 56, "sum_to_eth_waits": 45}

PROOFS = [
    Proof("fifo", ["prim/prim_fifo_sync"], parameters={"Depth": 4}),
    Proof("fifo_16", ["prim/prim_fifo_sync"], parameters={"Depth": 16}, top="fv_fifo"),
    Proof("pulse_sync", ["prim/prim_flop_2sync", "prim/prim_pulse_sync"], depth=6, cover=30, clocks=True),
    Proof("timer", ["soc/apb_timer"]),
    Proof("wdt", ["soc/apb_wdt"]),
    Proof("ahb_to_apb", ["soc/ahb_to_apb"]),
    Proof("ahb_demux", ["soc/ahb_demux"]),
    Proof("ahb_ram", ["soc/ahb_ram"]),
    Proof("eth_rx", ["soc/eth_rx"]),
    Proof("eth_tx", ["soc/eth_tx"], cover=30),
    Proof("ahb_rom", ["soc/ahb_rom"]),
    Proof("usb_host_if", ["prim/prim_flop_2sync", "periph/periph_rst_seq", "periph/usb_host_if"], engine=RIC3,
          cover=40),
    Proof("uart", ["soc/uart_tx", "soc/uart_rx"], engine=RIC3, cover=5),
    # No engine here finds a proof of these two for any length of time.
    Proof("spi", ["prim/prim_fifo_sync", "soc/apb_spi"], engine=RIC3, bounded=True, depth=40, cover=50),
    Proof("sdram_times", ["soc/sdram_ctrl"], engine="abc bmc3", bounded=True, depth=120, cover=70,
          top="fv_sdram_ctrl", parameters={"Part": 3}),
    *(Proof(f"sdram_{part}", ["soc/sdram_ctrl"], engine=RIC3, cover=70, top="fv_sdram_ctrl", parameters={"Part": i})
      for i, part in enumerate(("rules", "requests", "data"))),
    Proof("dcache", ["fv_model_ram", "soc/ahb_cache"], engine=RIC3, cover=30, top="fv_ahb_cache"),
    Proof("icache", ["fv_model_ram", "soc/ahb_cache"], engine=RIC3, cover=30, top="fv_ahb_cache",
          parameters={"Data": 0}),
    Proof("eth_cdc", ["fv_model_sync", "fv_model_ram", "fv_model_eth", "prim/prim_pulse_sync", "prim/prim_rst_sync",
                      "soc/apb_eth"], engine=RIC3, cover=100, clocks=True),
    # Each kind of copy twice: any copy while nothing waits, and one awkward copy with any timing. The covers show that
    # a whole copy fits in the clocks.
    *(Proof(f"dma_{name}{suffix}", ["fv_model_ram", "soc/apb_dma"], engine="smtbmc bitwuzla", bounded=True,
            depth=DMA_CLOCKS.get(name + suffix, 80), cover=DMA_CLOCKS.get(name + suffix, 80), top="fv_apb_dma",
            parameters={"Kind": kind, "Sum": s, **case}, slow=f"{name}{suffix}" not in ("fill", "to_eth"))
      for name, kind, s in (("fill", 0, 0), ("copy", 1, 0), ("from_eth", 2, 0), ("to_eth", 3, 0),
                            ("sum_from_eth", 2, 1), ("sum_to_eth", 3, 1))
      for suffix, case in (("", {"Ready": 1, "Last": 104 if kind == 2 else 76}),
                           ("_waits", {"Src": 3, "Dst": 13, "Width": 19, "Stride": -29}))),
]


# rIC3 starts 16 programs, so two at once can use up the memory
ONE_RIC3 = threading.Lock()


def tool(name):
    """Returns the command for a tool of the suite, or of the Python packages if there is no suite."""
    return str(SUITE / "bin" / name) if SUITE else f"yowasp-{name}"


def run(proof, task, build, engine="", timeout=0, bmc=0):
    """Run one sby task. Returns an error, or "" if it passed, and the seconds it took."""
    top = proof.top or f"fv_{proof.name}"
    files = [*PACKAGES, *(f"rtl/{f}.sv" if "/" in f else f"verification/formal/{f}.sv" for f in proof.files),
             f"verification/formal/{top}.sv"]
    names = " ".join(pathlib.Path(f).name for f in files)
    options = " ".join([*(f"-G {k}={v}" for k, v in proof.parameters.items()),
                        *(f"-D {d}" for d in proof.defines)])
    clocks = "clk2fflogic" if proof.clocks else "async2sync"
    folder = build / "formal" / "_".join([proof.name, task, *engine.split()])
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    if bmc:
        proof = dataclasses.replace(proof, depth=bmc, bounded=True)
    depth = proof.cover if task == "cover" else proof.depth
    mode = "bmc" if task == "prove" and proof.bounded else task
    engine = engine or ("smtbmc" if task == "cover" else proof.engine)
    if engine == "smtbmc":
        engine = "smtbmc yices" if SUITE else "smtbmc z3"
    if engine.startswith("smtbmc") and mode == "bmc":
        engine = engine.replace("smtbmc", "smtbmc --presat", 1)
    config = [
        "[options]", f"mode {mode}", f"depth {depth}", *(["multiclock on"] if proof.clocks else []),
        *([f"timeout {timeout}"] if timeout else []),
        "[engines]", engine,
        "[script]", f"read_slang --threads 1 --top {top} {options} {names}", f"prep -flatten -top {top}", clocks,
        "techmap t:$shiftx t:$shift", "setundef -anyseq",  # a "don't care" may be anything at any time
        "[files]", *(str(ROOT / f) for f in files),
    ]
    (folder / "run.sby").write_text("\n".join(config) + "\n")
    with ONE_RIC3 if engine == RIC3 else contextlib.nullcontext():
        started = time.monotonic()
        done = subprocess.run([tool("sby"), "--yosys", tool("yosys"), "--smtbmc", tool("yosys-smtbmc"),
                               "--witness", tool("yosys-witness"), "-f", "-d", "work", "run.sby"], cwd=folder,
                              capture_output=True, text=True, check=False)
        seconds = time.monotonic() - started
    log = done.stdout + done.stderr
    (folder / "log").write_text(log)
    if done.returncode == 0 and re.search(r"DONE \(PASS", log):
        return "", seconds
    if places := re.findall(r"(?:Assert failed|Unreached cover statement|failed assertion)[^\n]*", log):
        return places[0], seconds
    if re.search(r"engine_0 \([^)]*\) returned FAIL", log):
        return "Assert failed in a place that the engine could not show", seconds
    if reached := re.findall(r"DONE \((\w+)", log):
        return f"{reached[0].lower()}, see {folder}/log", seconds
    return f"see {folder}/log", seconds


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("names", nargs="*", help="proofs to run, all by default")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--build", type=pathlib.Path,
                        default=pathlib.Path(os.environ.get("BUILD", ROOT / "build")))
    parser.add_argument("--engine", default="", help='use this for the proofs, such as "abc pdr"')
    parser.add_argument("--bmc", type=int, default=0, help="only check this many clocks, to find mistakes quickly")
    parser.add_argument("--timeout", type=int, default=0, help="seconds for each task")
    parser.add_argument("--slow", action="store_true", help="only the proofs that take over ten minutes")
    parser.add_argument("--set", action="append", default=[], metavar="NAME=VALUE", help="change a parameter")
    args = parser.parse_args()
    if unknown := set(args.names) - {p.name for p in PROOFS}:
        parser.error(f"unknown: {', '.join(sorted(unknown))}")
    proofs = [p for p in PROOFS if (p.name in args.names if args.names else p.slow == args.slow)]
    changes = dict(c.split("=") for c in args.set)
    proofs = [dataclasses.replace(p, parameters={**p.parameters, **changes}) for p in proofs]
    skipped = [p for p in proofs if p.needs_suite() and not SUITE and not args.engine]
    proofs = [p for p in proofs if p not in skipped]
    for proof in skipped:
        print(f"SKIP formal_{proof.name} needs the OSS CAD Suite")
    # Yosys compiles itself on its first use, which must not happen in several jobs at once.
    subprocess.run([tool("yosys"), "-V"], capture_output=True, check=True)
    tasks = ("prove",) if args.engine or args.bmc else ("prove", "cover")
    passed = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        # The longest first, so that none is left at the end
        jobs = {(p.name, t): pool.submit(run, p, t, args.build.resolve(), args.engine if t == "prove" else "",
                                         args.timeout, args.bmc)
                for t in tasks for p in sorted(proofs, key=lambda p: not p.needs_suite())}
        for proof in proofs:
            results = {t: jobs[proof.name, t].result() for t in tasks}
            errors = [f"{t}: {error}" for t, (error, _) in results.items() if error]
            passed += not errors
            clocks = args.bmc or proof.bounded and proof.depth
            kind = f"holds for {clocks} clocks" if clocks else "proven"
            print(f"{'FAIL' if errors else 'PASS'} formal_{proof.name} {'; '.join(errors) or kind} "
                  f"({', '.join(f'{seconds:.0f} s' for _, seconds in results.values())})", flush=True)
    slow = 0 if args.names or args.slow else sum(p.slow for p in PROOFS)
    print(f"RESULT {passed} of {len(proofs)} proofs" + (f", {len(skipped)} skipped" if skipped else "") +
          (f", {slow} slow ones only on request" if slow else ""))
    return passed != len(proofs)


if __name__ == "__main__":
    sys.exit(main())
