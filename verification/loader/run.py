#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Run the loader tests, each in its own process, several at once.

  run.py [--jobs N] [test_net] [test_boot.BootTest.test_starts_zephyr] ...
"""

import argparse
import concurrent.futures
import os
import pathlib
import subprocess
import sys
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parent
TOOLS = HERE.parents[1] / "scripts/tools"
PATHS = [str(HERE), str(TOOLS), str(TOOLS / "g1flash")]
sys.path[:0] = PATHS


def names(suite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from names(item)
        else:
            yield item.id()


def run(name, timeout):
    start = time.monotonic()
    try:
        result = subprocess.run([sys.executable, "-m", "unittest", name], cwd=HERE, text=True,
                                env={**os.environ, "PYTHONPATH": os.pathsep.join(PATHS)},
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout, check=False)
        passed, log = result.returncode == 0, result.stdout
    except subprocess.TimeoutExpired as e:
        passed, log = False, f"{(e.stdout or b'').decode()}\nstopped after {timeout} s"
    skipped = passed and "skipped=" in log
    print(f"{'SKIP' if skipped else 'PASS' if passed else 'FAIL'} {name} {time.monotonic() - start:.0f} s", flush=True)
    if not passed:
        print(log, flush=True)
    return passed, skipped


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--timeout", type=int, default=5400, help="seconds for each test")
    parser.add_argument("tests", nargs="+")
    args = parser.parse_args()
    tests = list(names(unittest.defaultTestLoader.loadTestsFromNames(args.tests)))
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results = list(pool.map(lambda n: run(n, args.timeout), tests))
    skipped = sum(s for _, s in results)
    passed = sum(p for p, _ in results) - skipped
    print(f"RESULT {passed} of {len(tests)} tests" + (f", {skipped} skipped" if skipped else ""))
    return passed + skipped != len(tests) or not passed


if __name__ == "__main__":
    sys.exit(main())
