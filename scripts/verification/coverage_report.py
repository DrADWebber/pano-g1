#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Merge Verilator coverage files, and check them for our own RTL against the goal of 100%.

Everything must be covered, or waived with a reason in the given file. A waiver must name points that exist, and none of
them may be covered: a waiver says that something cannot happen. Waived points do not count in the table.

This replaces verilator_coverage, which the Python package of Verilator does not include.
"""

import argparse
import collections
import pathlib
import re
import sys
import tomllib

ROOT = pathlib.Path(__file__).resolve().parents[2]
KINDS = {"line": "line", "branch": "branch", "expr": "expression", "toggle": "toggle", "user": "property"}
Point = collections.namedtuple("Point", "file kind line column what")


def merge(names):
    """How often each point was hit. The same source in different tests or instances is one point."""
    points = collections.Counter()
    for name in names:
        with open(name, encoding="utf-8", errors="replace") as data:
            for entry in data:
                match = re.match(r"C '(.*)' (\d+)$", entry)
                if not match:
                    continue
                fields = dict(f.split("\x02", 1) for f in match[1].split("\x01") if "\x02" in f)
                kind = fields.get("page", "").split("/")[0].removeprefix("v_")
                path = re.search(r"(?:rtl/(?:soc|prim)|verification/sva)/[^/]+$", fields.get("f", ""))
                if kind in KINDS and path:
                    point = Point(path[0], kind, int(fields.get("l", 0)), fields.get("n", ""), fields.get("o", ""))
                    points[point] += int(match[2])
    return points


class Sources:
    def __init__(self):
        self.lines = {}

    def line(self, point):
        if point.file not in self.lines:
            self.lines[point.file] = (ROOT / point.file).read_text(encoding="utf-8").splitlines()
        return self.lines[point.file][point.line - 1].strip()

    def is_unused(self, point):
        """Signals that only mark others as deliberately unused have nothing to cover."""
        if point.kind == "toggle":
            return re.match(r"(\w+\.)*unused", point.what) is not None
        return point.kind == "expr" and "unused_" in self.line(point)


def numbers(bits):
    """The bit numbers in a text like "31:8, 3"."""
    found = set()
    for part in str(bits).replace(" ", "").split(","):
        high, _, low = part.partition(":")
        found |= set(range(int(low or high), int(high) + 1))
    return found


def split(point):
    """The signal, bit and direction of a toggle. The bit is None for a signal of one bit."""
    name, edge = point.what.rsplit(":", 1)
    match = re.fullmatch(r"(.*)\[(\d+)\]", name)
    return (match[1], int(match[2]), edge) if match else (name, None, edge)


def listing(points):
    """The points as text, with the bits of a signal in one entry."""
    found, signals = [], collections.defaultdict(list)
    for point in sorted(points):
        if point.kind == "toggle":
            name, bit, edge = split(point)
            signals[point.file, point.line, name, edge].append(bit)
        else:
            found.append(f"{point.file}:{point.line} {KINDS[point.kind]} {point.what}")
    for (file, line, name, edge), bits in sorted(signals.items()):
        ranges = []
        for bit in sorted(b for b in bits if b is not None):
            if ranges and ranges[-1][1] == bit - 1:
                ranges[-1][1] = bit
            else:
                ranges.append([bit, bit])
        text = ", ".join(f"{high}:{low}" if high > low else f"{low}" for low, high in reversed(ranges))
        found.append(f"{file}:{line} toggle {name}{f'[{text}]' if text else ''} {edge}")
    return found


def matches(waiver, point, sources):
    """A waiver names a signal, and perhaps its bits and the direction, or a line by its text."""
    if point.kind != waiver["kind"] or pathlib.Path(point.file).stem not in waiver["files"]:
        return False
    if point.kind != "toggle":
        return sources.line(point) == waiver["source"] and point.what == waiver.get("what", point.what)
    name, bit, edge = split(point)
    return (name in waiver["signals"] and ("bits" not in waiver or bit in numbers(waiver["bits"]))
            and edge == waiver.get("edge", edge))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--waivers", required=True)
    parser.add_argument("data", nargs="+")
    args = parser.parse_args()

    sources = Sources()
    points = {p: n for p, n in merge(args.data).items() if not sources.is_unused(p)}
    if not points:
        print("FAIL coverage: no data found")
        return 1

    problems, waived = [], set()
    with open(args.waivers, "rb") as file:
        waivers = tomllib.load(file)["waiver"]
    for waiver in waivers:
        name = f"{', '.join(waiver['files'])}: {waiver.get('source') or ', '.join(waiver['signals'])}"
        if not waiver.get("reason"):
            problems.append(f"waiver without a reason: {name}")
        found = {p for p in points if matches(waiver, p, sources)}
        for file in waiver["files"]:
            if not any(pathlib.Path(p.file).stem == file for p in found):
                problems.append(f"waiver for nothing in {file}: {name}")
        problems += [f"waived, but covered: {text}" for text in listing(p for p in found if points[p])]
        waived |= found
    problems += [f"not covered: {text}" for text in listing(p for p, n in points.items() if not n and p not in waived)]

    table = collections.defaultdict(lambda: [0, 0, 0])
    for point, count in points.items():
        for row in (pathlib.Path(point.file).name, "TOTAL"):
            cell = table[row, point.kind]
            if point in waived:
                cell[2] += 1
            else:
                cell[0] += count > 0
                cell[1] += 1
    print(f"{'hit/all +waived':22}" + "".join(f"{kind:>17}" for kind in KINDS.values()))
    for name in [*sorted({pathlib.Path(p.file).name for p in points}), "TOTAL"]:
        cells = [table.get((name, kind)) for kind in KINDS]
        print(f"{name:22}" + "".join(
            f"{f'{c[0]}/{c[1]}' + (f' +{c[2]}' if c[2] else '') if c else '-':>17}" for c in cells))

    hit, total, left_out = (sum(table["TOTAL", kind][i] for kind in KINDS) for i in range(3))
    if problems:
        print(f"\n{len(problems)} problems:\n" + "\n".join(f"  {p}" for p in problems))
    percent = "100" if hit == total else f"{100 * hit / total:.2f}"
    print(f"\n{'FAIL coverage:' if problems else 'RESULT'} {percent}% of {total} points, "
          f"{left_out} more waived for {len(waivers)} reasons")
    return bool(problems)


if __name__ == "__main__":
    sys.exit(main())
