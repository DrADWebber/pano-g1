#!/usr/bin/env bash
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

# Downloads the tools and libraries that the checks need into $PANO_DEPS (default ~/pano-g1-deps).
# It skips anything that is already there. Versions are pinned here and in requirements.txt.
#
# cocotb does not support the newest versions of Python at once. If python3 is too new, choose another:
#   PANO_PYTHON=python3.14 scripts/setup_deps.sh
#
# Not downloaded: the RISC-V compiler for "make isa", ISE, and the recorded 6502 instructions in $CPU_TESTS. See docs/spec/tools.md.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
deps="${PANO_DEPS:-$HOME/pano-g1-deps}"
mkdir -p "$deps"

if [ ! -d "$deps/venv" ]; then
  "${PANO_PYTHON:-python3}" -m venv "$deps/venv"
fi
"$deps/venv/bin/pip" install --quiet -r "$root/requirements.txt"

# fetch <folder> <url> <tag or commit>
fetch() {
  if [ -d "$deps/$1" ]; then
    echo "$1: already present"
    return
  fi
  git init -q "$deps/$1.partial"
  git -C "$deps/$1.partial" fetch -q --depth 1 "$2" "$3"
  git -C "$deps/$1.partial" checkout -q FETCH_HEAD
  if [ "$1" = riscv-tests ]; then
    git -C "$deps/$1.partial" submodule update -q --init --depth 1 env
  fi
  mv "$deps/$1.partial" "$deps/$1"
  echo "$1: done"
}

fetch uvm-verilator https://github.com/chipsalliance/uvm-verilator 5d72b6618acfddece7f09382a032ccbc05862fdc
fetch riscv-tests https://github.com/riscv-software-src/riscv-tests d11abcf43810c3f3abcb3e033d4b7de165cd07e7
fetch zephyr https://github.com/zephyrproject-rtos/zephyr refs/tags/v4.5.1
fetch fatfs https://github.com/zephyrproject-rtos/fatfs 4f60a12c58c3de4246857ad87c40239ecd93349b
# For "make riscv-formal": the checks, and the harness of the CPU's author, which our copy of the CPU leaves out.
fetch riscv-formal-h3 https://github.com/Wren6991/riscv-formal 9612d35e001baa5d32f03ed142a4cc39c11a14b0
if [ ! -d "$deps/hazard3-formal" ]; then
  fetch hazard3-source https://github.com/Wren6991/Hazard3 8af992930f71a69b0e06c38734c1094f41a05ca0
  mkdir "$deps/hazard3-formal"
  cp "$deps"/hazard3-source/test/formal/common/*.v "$deps"/hazard3-source/test/formal/riscv-formal/tb/* \
    "$deps/hazard3-formal"
  rm -rf "$deps/hazard3-source"
fi

if [ -z "${OSS_CAD_SUITE:-}" ]; then
  echo "OSS CAD Suite: install it by hand for all formal proofs; docs/spec/tools.md has the link"
fi
if [ ! -d "$deps/zephyr-sdk-1.0.1" ]; then
  echo "zephyr-sdk-1.0.1: install it by hand; docs/spec/tools.md has the link"
fi
