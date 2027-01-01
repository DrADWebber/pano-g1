#!/usr/bin/env bash
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

# Runs Xilinx ISE 14.7 in a container, because it is too old for current systems.
#
#   ise.sh build                 make the container image; run this once
#   ise.sh install               start the graphical installer. Install into the folder it suggests below
#   ise.sh licence               start the licence manager
#   ise.sh <command> [options]   run an ISE command in the current folder, for example: ise.sh map -help
#
# These can be set in the environment:
#   ISE_DIR         where ISE is installed (default ~/Xilinx)
#   ISE_INSTALLER   the unpacked installer (default ~/ise-installer/Xilinx_ISE_DS_Lin_14.7_1015_1)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ise_dir="${ISE_DIR:-$HOME/Xilinx}"
installer="${ISE_INSTALLER:-$HOME/ise-installer/Xilinx_ISE_DS_Lin_14.7_1015_1}"
image=localhost/pano-ise:14.7
settings="$ise_dir/14.7/ISE_DS/settings64.sh"

if [ $# -eq 0 ]; then
  sed -n '4,14s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
  exit 1
fi

if [ "$1" = build ]; then
  exec podman build -t "$image" "$here"
fi

mkdir -p "$ise_dir" "$HOME/.Xilinx"

# Files keep the same paths and owner inside the container. The network is the host's, because the
# licence is tied to the network card's address. The label option lets SELinux systems share the folders.
options=(--rm --userns=keep-id --network=host --security-opt label=disable
         -e HOME -v "$ise_dir:$ise_dir" -v "$HOME/.Xilinx:$HOME/.Xilinx")
if [ -t 0 ]; then
  options+=(-it)
fi

add_display() {
  if [ -z "${DISPLAY:-}" ]; then
    echo "error: no display. Run this in a terminal on the machine's own desktop" >&2
    exit 1
  fi
  options+=(-e DISPLAY -e QT_X11_NO_MITSHM=1 -v /tmp/.X11-unix:/tmp/.X11-unix)
  if [ -n "${XAUTHORITY:-}" ]; then
    options+=(-e XAUTHORITY -v "$XAUTHORITY:$XAUTHORITY:ro")
  fi
}

run_ise() {
  if [ ! -f "$settings" ]; then
    echo "error: ISE is not installed in $ise_dir. Run: $0 install" >&2
    exit 1
  fi
  # ISE's settings file would take our arguments as its own, so they are put aside first.
  # shellcheck disable=SC2016  # the inner shell expands these
  exec podman run "${options[@]}" "$image" bash -c \
    'settings="$1"; shift; command=("$@"); set --; source "$settings" > /dev/null; exec "${command[@]}"' ise "$settings" "$@"
}

case "$1" in
  install)
    add_display
    if [ ! -x "$installer/xsetup" ]; then
      echo "error: no installer in $installer" >&2
      exit 1
    fi
    echo "When it asks for the destination, enter: $ise_dir"
    exec podman run "${options[@]}" -v "$installer:$installer:ro" -w "$installer" "$image" ./xsetup
    ;;
  licence)
    add_display
    run_ise xlcm -manage
    ;;
  *)
    options+=(-v "$PWD:$PWD" -w "$PWD")
    run_ise "$@"
    ;;
esac
