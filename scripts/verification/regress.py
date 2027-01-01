#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Run every check through the Makefile and write the results to docs/vplan/STATUS.md.

Exits with an error if anything fails. A suite that cannot run because its tool is missing is
reported as NOT RUN, which also counts as an error unless --allow-missing is given.
"""

import argparse
import concurrent.futures
import dataclasses
import os
import pathlib
import platform
import re
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
STATUS = ROOT / "docs/vplan/STATUS.md"


@dataclasses.dataclass
class Suite:
    name: str
    target: str
    what: str
    needs: str = "verilator"
    path: str = ""      # an environment variable naming a folder that must exist
    random: bool = False    # run with several seeds
    timeout: int = 0        # seconds, if it needs more than the others
    late: bool = False      # run after all the others, because it uses the files of one of them
    result: str = "NOT RUN"
    detail: str = ""
    seconds: float = 0


SUITES = [
    Suite("Lint", "lint", "Verilator, all warnings"),
    Suite("Lint, second tool", "lint-slang", "slang", "cocotb-config"),
    Suite("Loader and firmware code", "lint-c", "cppcheck and GCC's analyzer", "cppcheck"),
    Suite("Scripts", "lint-scripts", "ruff and shellcheck", "ruff"),
    Suite("Style", "style", "Verible, lowRISC rules", "verible-verilog-lint"),
    Suite("Registers and requirements", "docs-check", "Cross-checks of documents and sources",
          "cocotb-config"),
    Suite("Formal proofs", "formal", "SymbiYosys, several engines", path="OSS_CAD_SUITE"),
    Suite("Code coverage of the block tests", "coverage", "Verilator", "cocotb-config"),
    Suite("Clock crossings", "cdc", "Yosys and our own check", path="OSS_CAD_SUITE"),
    *(Suite(f"Clock crossings with the {name}", f"cdc-{target}", "Yosys and our own check", path="OSS_CAD_SUITE")
      for name, target in (("Lynx", "lynx"), ("C64", "c64"), ("NES", "nes"), ("Master System", "sms"),
                           ("ZX Spectrum", "zx"))),
    Suite("Synthesis and size", "synth", "Yosys", "sv2v"),
    Suite("Place, route, pins and timing", "ise", "Xilinx ISE", "podman", "ISE_DIR"),
    Suite("Routed design starting up", "netlist", "SystemVerilog testbench on ISE's netlist", "podman", "ISE_DIR",
          late=True),
    Suite("USB bridge", "tb_usb_host_if", "SystemVerilog testbench"),
    Suite("Ethernet pins", "tb_eth_mii_if", "SystemVerilog testbench"),
    Suite("SDRAM controller and pins", "tb_sdram_phy", "SystemVerilog testbench"),
    Suite("VGA, clocks and idle pins", "tb_pano_g1_top", "SystemVerilog testbench"),
    Suite("Bus fabric", "cocotb-fabric", "cocotb", "cocotb-config", random=True),
    Suite("Caches and SDRAM", "cocotb-sdram", "cocotb", "cocotb-config", random=True),
    Suite("Display", "cocotb-disp", "cocotb", "cocotb-config", random=True),
    Suite("Sound", "cocotb-audio", "cocotb", "cocotb-config", random=True),
    Suite("USB block", "cocotb-usb", "cocotb", "cocotb-config", random=True),
    Suite("Copy engine", "cocotb-dma", "cocotb", "cocotb-config", random=True),
    Suite("Timer", "cocotb-timer", "cocotb", "cocotb-config", random=True),
    Suite("GPIO", "cocotb-gpio", "cocotb", "cocotb-config", random=True),
    Suite("UART", "cocotb-uart", "cocotb", "cocotb-config", random=True),
    Suite("SPI", "cocotb-spi", "cocotb", "cocotb-config", random=True),
    Suite("Watchdog", "cocotb-wdt", "cocotb", "cocotb-config", random=True),
    Suite("Ethernet MAC", "cocotb-eth", "cocotb", "cocotb-config", random=True),
    Suite("Ethernet MAC, random traffic", "pyuvm-eth", "pyuvm", "cocotb-config", random=True),
    Suite("UART, random traffic", "pyuvm-uart", "pyuvm", "cocotb-config", random=True),
    Suite("UART, loopback", "uvm-uart", "SystemVerilog UVM", path="UVM_HOME"),
    Suite("CPU instructions from block RAM", "isa-ram", "riscv-tests", "riscv64-unknown-elf-gcc", "RISCV_TESTS"),
    Suite("CPU instructions from SDRAM", "isa-sdram", "riscv-tests", "riscv64-unknown-elf-gcc", "RISCV_TESTS"),
    Suite("6502 for the machines", "cpu-6502", "SingleStepTests, recorded programs", path="CPU_TESTS"),
    Suite("65SC02 for the machines", "cpu-65sc02", "SingleStepTests, recorded programs", path="CPU_TESTS"),
    Suite("Z80 for the machines", "cpu-z80", "SingleStepTests, recorded programs", path="CPU_TESTS"),
    Suite("Atari Lynx without its memory", "lynx-core", "Recordings of an emulator"),
    Suite("Atari Lynx on the SDRAM", "lynx", "Recordings of an emulator"),
    Suite("Commodore 64 without its memory", "c64-core", "Recordings of an emulator"),
    Suite("Commodore 64 on the SDRAM", "c64", "Recordings of an emulator"),
    Suite("NES without its memory", "nes-core", "Recordings of an emulator"),
    Suite("NES on the SDRAM", "nes", "Recordings of an emulator"),
    Suite("Master System without its memory", "sms-core", "Recordings of an emulator"),
    Suite("Master System on the SDRAM", "sms", "Recordings of an emulator"),
    Suite("ZX Spectrum without its memory", "zx-core", "Recordings of an emulator"),
    Suite("ZX Spectrum on the SDRAM", "zx", "Recordings of an emulator"),
    Suite("ZX Spectrum's tapes and snapshots", "zx-files", "C++ simulation"),
    Suite("Machine, its registers and picture", "cocotb-machine", "cocotb", "cocotb-config", random=True),
    Suite("Synthesis and size with the Lynx", "synth-lynx", "Yosys", "sv2v"),
    Suite("Synthesis and size with the C64", "synth-c64", "Yosys", "sv2v"),
    Suite("Synthesis and size with the NES", "synth-nes", "Yosys", "sv2v"),
    Suite("Synthesis and size with the Master System", "synth-sms", "Yosys", "sv2v"),
    Suite("Synthesis and size with the ZX Spectrum", "synth-zx", "Yosys", "sv2v"),
    Suite("Zephyr hello world", "zephyr-hello", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr panel sample", "zephyr-panel", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr screen sample", "zephyr-screen", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr sound sample", "zephyr-sound", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Archives", "archive", "Against Python's, sanitizers", random=True),
    Suite("Keys for each machine", "keymap", "C test"),
    *(Suite(f"Zephyr, games on {name}", f"zephyr-games-{name}", "C++ simulation", "cmake", "ZEPHYR_BASE")
      for name in ("lynx", "c64", "nes", "sms", "zx")),
    Suite("Gamepad reports", "hid-pad", "Random tests, sanitizers", random=True),
    Suite("Zephyr, keyboard and gamepads", "zephyr-input", "C++ simulation", "cmake", "ZEPHYR_BASE", random=True),
    Suite("Zephyr, fast memory stick", "zephyr-usb", "C++ simulation", "cmake", "ZEPHYR_BASE", random=True),
    Suite("Zephyr, slow memory stick", "zephyr-usb-full", "C++ simulation", "cmake", "ZEPHYR_BASE", random=True),
    Suite("Zephyr, stick pulled out", "zephyr-usb-unplug", "C++ simulation", "cmake", "ZEPHYR_BASE", random=True),
    Suite("Zephyr terminal sample", "zephyr-terminal", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr starting the Lynx", "zephyr-lynx", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr starting the Commodore 64", "zephyr-c64", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr starting the NES", "zephyr-nes", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr starting the Master System", "zephyr-sms", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Zephyr starting the ZX Spectrum", "zephyr-zx", "C++ simulation", "cmake", "ZEPHYR_BASE"),
    Suite("Terminal text and sequences", "terminal", "Python and C", "cc"),
    Suite("Zephyr on the pins", "cocotb-soc", "cocotb", "cmake", "ZEPHYR_BASE"),
    Suite("Loader and Zephyr on the whole chip", "cocotb-board", "cocotb", "cmake", "ZEPHYR_BASE"),
]
SUITES += [
    Suite(f"Loader: {what}", f"loader-{name}", method, "cmake", "ZEPHYR_BASE", late=name == "flash-full",
          timeout=6000 if name == "flash-full" else 0)
    for what, name, method in (
        ("network", "net", "C++ simulation"), ("starting Zephyr", "boot", "C++ simulation"),
        ("Zephyr's network", "zephyr-net", "C++ simulation"),
        ("flash protocol", "protocol", "C++ simulation"),
        ("writing the flash", "flash-write", "g1flash on a simulated G1"),
        ("interrupted writes", "flash-repair", "g1flash on a simulated G1"),
        ("whole flash at full size", "flash-full", "g1flash on a simulated G1"),
    )
]
SUITES += [
    Suite(f"Kernel: {what}", f"zephyr-test-{name}", "Zephyr test", "cmake",
          "ZEPHYR_BASE")
    for what, name in (
        ("common services", "common"), ("interrupts and threads", "context"),
        ("timers", "timer.timer_api"), ("scheduler", "sched.schedule_api"),
        ("semaphores", "semaphore.semaphore"), ("mutexes", "mutex.mutex_api"),
        ("queues", "queue"), ("message queues", "msgq.msgq_api"),
    )
]

# Built first, so that suites running at the same time do not build the same thing twice.
SHARED = ["{build}/sim_soc/sim_soc", "{build}/sim_soc_ram/sim_soc", "{build}/sim_soc_lynx/sim_soc",
          "{build}/sim_soc_c64/sim_soc", "{build}/sim_soc_nes/sim_soc",
          "{build}/sim_soc_sms/sim_soc", "{build}/sim_soc_zx/sim_soc",
          "{build}/sim_g1/sim_g1", "{build}/sim_g1_fast/sim_g1", "loader",
          "{build}/zephyr/panel.hex", "{build}/zephyr/screen.hex", "{build}/zephyr/sound.hex",
          "{build}/zephyr/terminal.hex", "{build}/zephyr/usb.hex",
          "{build}/zephyr/input.hex", "{build}/zephyr/games.hex",
          "{build}/zephyr/hello.hex", "{build}/zephyr/lynx.hex", "{build}/zephyr/c64.hex",
          "{build}/zephyr/nes.hex", "{build}/zephyr/sms.hex", "{build}/zephyr/zx.hex",
          "{build}/zephyr/board.hex", "{build}/zephyr/net.hex",
          "{build}/synth/pano_g1_top.edf"]


def summarize(log):
    """The most useful numbers in a suite's output."""
    if m := re.search(r"TESTS=(\d+) PASS=(\d+) FAIL=(\d+)", log):
        extra = re.findall(r"functional coverage (\d+/\d+)", log)
        return f"{m[2]} of {m[1]} tests" + (f", functional coverage {extra[-1]}" if extra else "")
    if m := re.search(r"RESULT (.*)", log):
        return m[1]
    if m := re.search(r"checked \d+ bytes and \d+ scratch reads", log):
        return m[0]
    if ztests := re.findall(r"^ *(PASS|FAIL|SKIP) - ", log, re.M):
        return (f"{ztests.count('PASS')} passed, {ztests.count('FAIL')} failed, "
                f"{ztests.count('SKIP')} skipped by Zephyr")
    if m := re.search(r"\[sim\] \w+ after \d+ cycles", log):
        return m[0].removeprefix("[sim] ")
    return ""


def make(target, build, seed, timeout):
    log = build / "logs" / (target.replace(str(build), "").strip("/").replace("/", "_") + ".log")
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("w") as out:
        try:
            code = subprocess.run(["make", target, f"BUILD={build}", f"SEED={seed}"], cwd=ROOT,
                                  stdout=out, stderr=subprocess.STDOUT, timeout=timeout,
                                  check=False).returncode
        except subprocess.TimeoutExpired:
            code = -1
            out.write(f"\nstopped after {timeout} s\n")
    return code, log.read_text(errors="replace")


def run_suite(suite, build, seed, timeout, seeds):
    folder = os.environ.get(suite.path, "") if suite.path else str(ROOT)
    if not shutil.which(suite.needs):
        suite.detail = f"{suite.needs} not found"
    elif not folder or not pathlib.Path(folder).is_dir():
        suite.detail = f"{suite.path} is not a folder"
    else:
        timeout = max(timeout, suite.timeout)
        start = time.monotonic()
        count = seeds if suite.random else 1
        for i in range(count):
            code, log = make(suite.target, build, seed + i, timeout)
            if code:
                break
        suite.seconds = time.monotonic() - start
        suite.result = "PASS" if code == 0 else "FAIL"
        suite.detail = summarize(log) if code != -1 else f"stopped after {timeout} s"
        if code and suite.random:
            suite.detail += f", seed {seed + i}"
        elif count > 1:
            suite.detail += f", {count} seeds"
    print(f"{suite.result:8} {suite.target:16} {suite.seconds:5.0f} s  {suite.detail}", flush=True)


def output(*cmd):
    try:
        return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=False).stdout.strip()
    except OSError:
        return ""


def revision():
    commit = output("git", "rev-parse", "HEAD")
    if not commit:
        return "not in git yet"
    return commit + (" plus uncommitted changes" if output("git", "status", "--porcelain") else "")


def write_status(seed, seeds):
    passed = sum(s.result == "PASS" for s in SUITES)
    zephyr = pathlib.Path(os.environ.get("ZEPHYR_BASE", "")) / "VERSION"
    version = ".".join(re.findall(r"^(?:VERSION_M\w+|PATCHLEVEL) = (\d+)", zephyr.read_text(),
                                  re.M)) if zephyr.is_file() else "none"
    compiler = output("riscv64-unknown-elf-gcc", "-dumpfullversion") or "none"
    lines = [
        "# Verification status", "",
        "Written by `make regress`. Do not edit by hand. The approach and known gaps are in the",
        "[verification plan](README.md).", "",
        f"**{passed} of {len(SUITES)} suites passed.**", "",
        "| | |", "|---|---|",
        f"| Git commit | {revision()} |",
        f"| Random seeds | {seeds}, starting at {seed} |",
        f"| Verilator | {(output('verilator', '--version').split() + ['none'] * 2)[1]} |",
        f"| Python | {platform.python_version()} |",
        f"| RISC-V GCC | {compiler} |",
        f"| Zephyr | {version} |", "",
        "| Suite | Method | Result | Details | Command |", "|---|---|---|---|---|",
    ]
    lines += [f"| {s.name} | {s.what} | {'**FAIL**' if s.result == 'FAIL' else s.result} | "
              f"{s.detail} | `make {s.target}` |" for s in SUITES]
    STATUS.write_text("\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=4, help="suites to run at once")
    parser.add_argument("--seed", type=int, default=int(time.time()) % 1_000_000_000)
    parser.add_argument("--build", type=pathlib.Path,
                        default=pathlib.Path(os.environ.get("BUILD", ROOT / "build")))
    parser.add_argument("--timeout", type=int, default=1800, help="seconds for each suite")
    parser.add_argument("--seeds", type=int, default=10, help="runs of each random suite")
    parser.add_argument("--allow-missing", action="store_true")
    args = parser.parse_args()
    build = args.build.resolve()

    print(f"seed {args.seed}, logs in {build}/logs", flush=True)
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        list(pool.map(lambda t: make(t.format(build=build), build, args.seed, args.timeout),
                      SHARED))
        for late in (False, True):
            list(pool.map(lambda s: run_suite(s, build, args.seed, args.timeout, args.seeds),
                          [s for s in SUITES if s.late == late]))

    write_status(args.seed, args.seeds)
    print(f"wrote {STATUS.relative_to(ROOT)}")
    allowed = {"PASS", "NOT RUN"} if args.allow_missing else {"PASS"}
    return any(s.result not in allowed for s in SUITES)


if __name__ == "__main__":
    sys.exit(main())
