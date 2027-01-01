#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check that every requirement in the specification has a test that exists.

The verification plan has a table with rows of "| SYS-1 | `suite`, `suite: test` | notes |". A suite is a
make target that the regression runs. "Gap" instead of a suite marks a requirement that is not tested.
"""

import pathlib
import re
import sys

from regress import SUITES

ROOT = pathlib.Path(__file__).resolve().parents[2]


def rows(path):
    found = re.findall(r"^\| ([A-Z]+-\d+) \| ([^|]*)", (ROOT / path).read_text(), re.M)
    names = [name for name, _ in found]
    for name in {n for n in names if names.count(n) > 1}:
        report(f"{path}: {name} appears more than once")
    return dict(found)


errors = []


def report(text):
    errors.append(text)


def main():
    spec, plan = rows("docs/spec/README.md"), rows("docs/vplan/README.md")
    for name in spec.keys() - plan.keys():
        report(f"{name} is not in the verification plan")
    for name in plan.keys() - spec.keys():
        report(f"{name} is not in the specification")
    targets = {suite.target for suite in SUITES}
    sources = "\n".join(p.read_text() for p in (ROOT / "verification").rglob("test_*.py"))
    tests = set(re.findall(r"^ *(?:async def|def|class) (\w+)\(", sources, re.M))
    tests |= {p.stem for p in (ROOT / "verification/formal").glob("fv_*.sv")}
    gaps = 0
    for name, cell in plan.items():
        pointers = re.findall(r"`([^`]+)`", cell)
        if not pointers:
            gaps += 1
            if "Gap" not in cell:
                report(f"{name} has no test")
        for pointer in pointers:
            target, _, test = pointer.partition(": ")
            if target not in targets:
                report(f"{name}: the regression does not run {target}")
            if test and test not in tests:
                report(f"{name}: there is no test called {test}")
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    print(f"RESULT {len(spec) - gaps} of {len(spec)} requirements have tests")
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
