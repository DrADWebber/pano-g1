#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Build the official RISC-V instruction tests and run them on the simulated SoC, from either RAM."""

import argparse
import concurrent.futures
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
ISA_DIR = ROOT / "verification/isa"
FAMILIES = ("rv32ui", "rv32um", "rv32uc")

# These must fail. A pass is reported as an error so that this list stays correct.
EXPECTED_FAILURES = {
    "rv32ui-ma_data": "misaligned accesses trap, which the RISC-V specification allows",
    "rv32ui-fence": "Hazard3 traps on fences with reserved fields set; see fence_legal.S",
    "rv32ui-fence_i": "Hazard3 traps on fence.i with reserved fields set; see fence_legal.S",
}


def run(cmd):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=120, check=False)


def run_test(source, name, args):
    out = args.build / name
    elf = out.with_suffix(".elf")
    build = run([
        f"{args.cross}gcc", "-march=rv32imc_zicsr_zifencei", "-mabi=ilp32", "-static",
        "-mcmodel=medany", "-nostdlib", "-nostartfiles", f"-I{args.tests}/env/p",
        f"-I{args.tests}/isa/macros/scalar", f"-T{ISA_DIR}/link.ld",
        f"-Wl,--defsym=BASE={args.base}", source, "-o", elf])
    if build.returncode:
        return False, "build failed: " + build.stderr.strip()[-300:]
    run([f"{args.cross}objcopy", "-O", "binary", elf, out.with_suffix(".bin")])
    run([sys.executable, ROOT / "scripts/tools/bin2hex.py", out.with_suffix(".bin"), out])
    symbols = run([f"{args.cross}nm", elf]).stdout.splitlines()
    tohost = next(line.split()[0] for line in symbols if line.endswith(" tohost"))
    memory = "firmware" if int(args.base, 0) == 0 else "sdram"
    sim = run([args.sim, f"+{memory}={out}.hex", f"+tohost=0x{tohost}", "+cycles=200000"])
    return sim.returncode == 0, " ".join(sim.stderr.split())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tests", type=pathlib.Path, required=True, help="riscv-tests checkout")
    parser.add_argument("--sim", type=pathlib.Path, required=True, help="sim_soc program")
    parser.add_argument("--build", type=pathlib.Path, required=True)
    parser.add_argument("--base", default="0", help="address of the RAM to run from")
    parser.add_argument("--cross", default="riscv64-unknown-elf-")
    parser.add_argument("-j", "--jobs", type=int, default=4)
    args = parser.parse_args()
    args.build.mkdir(parents=True, exist_ok=True)

    tests = {f"{fam}-{s.stem}": s for fam in FAMILIES
             for s in sorted((args.tests / "isa" / fam).glob("*.S"))}
    if not tests:
        parser.error(f"no tests found in {args.tests}/isa")
    tests["fence_legal"] = ISA_DIR / "fence_legal.S"

    good = bad = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results = pool.map(lambda item: run_test(item[1], item[0], args), tests.items())
        for name, (passed, detail) in zip(tests, results, strict=True):
            expected = name not in EXPECTED_FAILURES
            if passed == expected and "build failed" not in detail:
                good += 1
                if not expected:
                    print(f"XFAIL {name}: {EXPECTED_FAILURES[name]}")
            else:
                bad += 1
                print(f"FAIL  {name}: {'passed unexpectedly' if passed else detail}")
    print(f"RESULT pass={good - len(EXPECTED_FAILURES)} xfail={len(EXPECTED_FAILURES)} fail={bad}"
          if not bad else f"RESULT ok={good} fail={bad}")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
