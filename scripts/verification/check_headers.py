#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Check that every source file of ours starts with the copyright and licence lines."""

import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
COPYRIGHT = "Copyright (c) 2026 A D Webber"
GPL = "scripts/tools/g1flash/"          # based on code under the GPL
OTHERS = ("rtl/vendor/", "docs/lowrisc-style/")
NO_HEADER = (".md", ".gz", "LICENSE", "vendor-prefixes.txt")


def main():
    names = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split("\n")
    files = [n for n in names if n and not n.startswith(OTHERS) and not n.endswith(NO_HEADER)]
    bad = 0
    for name in files:
        head = "\n".join((ROOT / name).read_text(encoding="utf-8").split("\n")[:6])
        licence = "GPL-3.0-or-later" if name.startswith(GPL) else "Apache-2.0"
        if COPYRIGHT not in head or f"SPDX-License-Identifier: {licence}" not in head:
            print(f"ERROR {name}: needs \"{COPYRIGHT}\" and \"SPDX-License-Identifier: {licence}\" at its start")
            bad += 1
    print(f"{'FAIL' if bad or not files else 'RESULT'} {len(files) - bad} of {len(files)} files have their headers")
    return bool(bad or not files)


if __name__ == "__main__":
    sys.exit(main())
