#!/usr/bin/env bash
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

# Places and routes the netlist from "make synth" with ISE, checks the timing and writes a bitstream.
#
#   build.sh <folder with pano_g1_top.edf> [output folder]
#
# It does not touch the hardware. Read "Updating a G1" in docs/spec/README.md before using the bitstream.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
part="${ISE_PART:-xc3s1600e-fg320-4}"      # -4 is the slower grade, so its timing also holds for -5
seed="${ISE_SEED:-1}"                      # placement seed, 1 to 100
top=pano_g1_top

if [ $# -lt 1 ] || [ ! -f "$1/$top.edf" ]; then
  sed -n '4,8s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
  exit 1
fi
out="${2:-$1/ise_$seed}"
mkdir -p "$out"
python3 "$here/fix_edif.py" "$1/$top.edf" "$out/$top.edf"
cp "$root/constraints/pano_g1.ucf" "$out"
cd "$out"
rm -f "$top.bit" "$top.twr"

step() {
  echo "== $1"
  if ! "$here/ise.sh" "$@" > "$1.log" 2>&1; then
    # Some steps report errors only in their own report files.
    grep -hA5 "^ERROR" "$1.log" "$1.map" 2> /dev/null || tail -20 "$1.log"
    exit 1
  fi
}

step ngdbuild -intstyle silent -p "$part" -uc pano_g1.ucf "$top.edf" "$top.ngd"
step map -intstyle silent -p "$part" -timing -ol high -t "$seed" -cm speed -pr b -w -o map.ncd "$top.ngd" "$top.pcf"
step par -intstyle silent -ol high -t "$seed" -w map.ncd "$top.ncd" "$top.pcf"
python3 "$here/check_pins.py" pano_g1.ucf "${top}_pad.csv"
step trce -intstyle silent -v 10 -u 20 "$top.ncd" -o "$top.twr" "$top.pcf"
grep -E "Timing errors|Minimum period|^ *(Number of (Slices|RAMB16s|occupied Slices|4 input LUTs|Slice Flip Flops)|Total Number)" \
  map.mrp "$top.twr" | sed 's/^[^:]*://' | sort -u
if ! grep -q "Timing errors: 0 " "$top.twr"; then
  echo "error: timing is not met, so there is no bitstream. See $out/$top.twr"
  exit 1
fi
step bitgen -intstyle silent -w -g StartupClk:CClk -g UnusedPin:PullDown "$top.ncd" "$top.bit" "$top.pcf"
ls -l "$PWD/$top.bit"
echo "RESULT timing met on $part, $(grep -oE 'Maximum frequency: *[0-9.]+MHz' "$top.twr" | grep -oE '[0-9.]+MHz') of 25 MHz needed"
