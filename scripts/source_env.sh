# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
#
# shellcheck shell=bash
#
# Sets up the tools for this project. Use it from any folder: source scripts/source_env.sh
#
# It uses the Python environment and downloads made by scripts/setup_deps.sh. To change any path, set it
# in scripts/local_env.sh, which is read first and is not part of the project. On a machine that has
# environment modules, list the ones to load there too, for example:
#   PANO_MODULES="python/3.13 verilator/v5.052"

PANO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PANO_ROOT

if [ -f "$PANO_ROOT/scripts/local_env.sh" ]; then
  . "$PANO_ROOT/scripts/local_env.sh"
fi

# Everything downloaded goes here. It is outside the project because Zephyr is large, and because
# Windows folders are slow from WSL.
export PANO_DEPS="${PANO_DEPS:-$HOME/pano-g1-deps}"

if type module > /dev/null 2>&1; then
  for _pano_module in ${PANO_MODULES:-}; do
    if module is-avail "$_pano_module" 2> /dev/null; then
      module load "$_pano_module"
    fi
  done
  unset _pano_module
fi

if [ -f "$PANO_DEPS/venv/bin/activate" ]; then
  . "$PANO_DEPS/venv/bin/activate"
  # The Python package of Verilator keeps its programs out of the normal place.
  _pano_verilator="$(python -c 'import os, verilator; print(os.path.dirname(verilator.__file__))' \
    2> /dev/null)/bin"
  if [ -x "$_pano_verilator/verilator" ]; then
    PATH="$_pano_verilator:$PATH"
  fi
  unset _pano_verilator
fi

for _pano_dir in "$PANO_DEPS/riscv/bin" "$PANO_DEPS/verible/bin" "$PANO_DEPS/sv2v"; do
  if [ -d "$_pano_dir" ]; then
    PATH="$_pano_dir:$PATH"
  fi
done
unset _pano_dir
export PATH

export ZEPHYR_BASE="${ZEPHYR_BASE:-$PANO_DEPS/zephyr}"
export ZEPHYR_SDK_INSTALL_DIR="${ZEPHYR_SDK_INSTALL_DIR:-$PANO_DEPS/zephyr-sdk-1.0.1}"
export ZEPHYR_TOOLCHAIN_VARIANT="${ZEPHYR_TOOLCHAIN_VARIANT:-zephyr}"
export RISCV_TESTS="${RISCV_TESTS:-$PANO_DEPS/riscv-tests}"
export CPU_TESTS="${CPU_TESTS:-$PANO_DEPS/cpu-tests}"
export ISE_DIR="${ISE_DIR:-$HOME/Xilinx}"
export UVM_HOME="${UVM_HOME:-$PANO_DEPS/uvm-verilator}"
