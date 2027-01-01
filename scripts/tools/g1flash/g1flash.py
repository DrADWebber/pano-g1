#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""Back up, write and restore a Pano Logic G1's flash over Ethernet.

Works with a G1 that runs the stock Pano Logic firmware or a compatible flash loader. See README.md.
"""
from __future__ import annotations

import argparse
import ipaddress
import signal
import socket
import sys
from pathlib import Path

import bitstream
import engine
import tnp
from engine import FLASH_SIZE, Device, Incomplete, Refused, Store

EXIT_OK, EXIT_REFUSED, EXIT_USAGE, EXIT_INCOMPLETE = 0, 1, 2, 3
DEFAULT_STORE = Path(__file__).resolve().parent / "backups"
GUARD_PORT = 48321

DO_NOT_POWER_OFF = """
*******************************************************************
  THE WRITE DID NOT FINISH.   DO NOT POWER OFF OR UNPLUG THE G1.
  It is still running its old design, so this can be repaired now.
  Losing power now would leave it needing a JTAG or SPI programmer.

  Fix the network if needed, then run:   {cmd}
*******************************************************************"""


def log(msg: str) -> None:
    print(msg, flush=True)


def progress(label: str, done: int, total: int) -> None:
    if done == total:
        print(f"\r{label}: done     ", flush=True)
    elif sys.stdout.isatty():
        print(f"\r{label}: {done * 100 // total:3d}%", end="", flush=True)


def single_instance() -> socket.socket:
    """Hold a local port so that two copies cannot write at once. Freed on exit, even a crash."""
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.bind(("127.0.0.1", GUARD_PORT))
    except OSError:
        s.close()
        raise Refused("another g1flash is already running") from None
    return s


def open_device(args: argparse.Namespace) -> Device:
    dev = Device(args.host, args.port, args.timing)
    i = dev.identity
    log(f"Connected to {args.host}: MAC {i.mac}, board 0x{i.board_id:08X}, "
        f"firmware {i.fpga_rev >> 16}.{i.fpga_rev & 0xFFFF}")
    return dev


def confirm(args: argparse.Namespace, mac: str) -> None:
    if args.yes:
        return
    want = mac.replace(":", "")[-4:]
    log("\nKeep the G1 powered and connected until this finishes.")
    try:
        got = input(f"Type the last 4 characters of its MAC address ({want}) to continue: ")
    except EOFError:
        got = ""
    if got.strip().lower() != want:
        raise Refused("not confirmed")


def run_write(args: argparse.Namespace, dev: Device, store: Store, live: bytes, target: bytes) -> int:
    engine.check_bootable(target, "the final image")
    todo = engine.differing(live, target)
    if not todo:
        store.pending.unlink(missing_ok=True)
        log("The flash already matches. Nothing to write.")
        return EXIT_OK
    log(f"{len(todo)} of {engine.SECTORS} sectors need writing: {', '.join(map(str, todo))}")
    if args.dry_run:
        log("Dry run: nothing was written.")
        return EXIT_OK
    confirm(args, dev.identity.mac)

    stop = False

    def on_signal(*_):
        nonlocal stop
        stop = True
        log("\nStopping after the current sector...")

    old = signal.signal(signal.SIGINT, on_signal)
    try:
        engine.write_image(dev, store, live, target, log, progress, lambda: stop)
    except Incomplete as e:
        log(f"\nERROR: {e}")
        extra = f' --store "{args.store}"' if args.store != DEFAULT_STORE else ""
        log(DO_NOT_POWER_OFF.format(cmd=f"python3 g1flash.py resume {args.host}{extra}"))
        return EXIT_INCOMPLETE
    finally:
        signal.signal(signal.SIGINT, old)
    log("\nSuccess: every byte was written and checked. Power-cycle the G1 to load it.")
    return EXIT_OK


def snapshot(args: argparse.Namespace, dev: Device, store: Store, extra: Path | None = None) -> bytes:
    live = engine.read_twice(dev, progress)
    path = store.save_backup(live, dev.identity, extra)
    log(f"Backup saved: {path}")
    return live


def refuse_if_pending(store: Store) -> None:
    if store.pending.exists():
        raise Refused("an earlier write to this G1 did not finish. Run 'resume' to finish it, or "
                      "'restore --discard-pending' to go back to a full backup")


def cmd_discover(args: argparse.Namespace) -> int:
    targets = ["255.255.255.255"]
    if args.subnet:
        net = ipaddress.ip_network(args.subnet, strict=False)
        if net.num_addresses > 1024:
            raise Refused("subnet is too large; use /22 or smaller")
        targets = [str(h) for h in net.hosts()]
    found = tnp.discover(targets, args.timeout, args.port)
    for ip, board in sorted(found.items()):
        log(f"{ip:15s}  board 0x{board:08X}")
    if not found:
        log("No G1 answered. On WSL2 broadcasts do not reach your network: "
            "try --subnet, or run this with Windows Python.")
    return EXIT_OK if found else EXIT_REFUSED


def cmd_info(args: argparse.Namespace) -> int:
    with open_device(args) as dev:
        engine.require_supported(dev.identity)
        data = dev.read(0, 64)
        log(f"Flash starts with: {data[:16].hex(' ')}")
        ok = bitstream.SYNC in data
        log("Looks like a Xilinx bitstream." if ok else "WARNING: no Xilinx bitstream marker found.")
        if Store(args.store, dev.identity.mac).pending.exists():
            log("WARNING: an earlier write did not finish. Do not power off; run 'resume'.")
    return EXIT_OK


def cmd_backup(args: argparse.Namespace) -> int:
    if args.output and args.output.exists():
        raise Refused(f"{args.output} already exists")
    with open_device(args) as dev:
        engine.require_supported(dev.identity)
        dev.try_lock()
        live = snapshot(args, dev, Store(args.store, dev.identity.mac), args.output)
    if args.output:
        log(f"Copy saved:   {args.output}")
    try:
        info = bitstream.validate(live)
        log(f"Contents check: valid G1 bitstream, {info.length} bytes, {info.crc_checks} checksums OK")
    except bitstream.BitstreamError as e:
        log(f"WARNING: both reads matched, but the contents are not a valid G1 bitstream: {e}")
        return EXIT_REFUSED
    return EXIT_OK


def cmd_check(args: argparse.Namespace) -> int:
    data = args.file.read_bytes()
    if len(data) == FLASH_SIZE:
        data, mac = engine.load_backup(args.file)
        log(f"Full backup{f' of {mac}' if mac else ' (no .json file, so its checksum is unknown)'}")
    info = engine.check_bootable(bitstream.strip_bit_header(data), str(args.file))
    log(f"OK: XC3S1600E bitstream, {info.length} bytes, {info.crc_checks} checksums OK")
    return EXIT_OK


def cmd_verify(args: argparse.Namespace) -> int:
    want = bitstream.strip_bit_header(args.file.read_bytes())
    if not 0 < len(want) <= FLASH_SIZE:
        raise Refused(f"{args.file} does not fit the flash")
    with open_device(args) as dev:
        engine.require_supported(dev.identity)
        size = (len(want) + 3) & ~3
        got = dev.read(0, size, progress=lambda n: progress("Reading", n, size))[:len(want)]
    if len(got) != len(want):
        raise Refused(f"read {len(got)} bytes instead of {len(want)}")
    bad = sum(a != b for a, b in zip(got, want))
    log(f"{bad} bytes differ." if bad else "Match.")
    return EXIT_REFUSED if bad else EXIT_OK


def cmd_write(args: argparse.Namespace) -> int:
    parts: list[tuple[int, bytes, str]] = []
    if args.bitstream:
        raw = bitstream.strip_bit_header(args.bitstream.read_bytes())
        engine.check_bootable(raw, str(args.bitstream))
        parts.append((0, raw, "bitstream"))
    for item in args.data:
        off_s, sep, name = item.partition(":")
        try:
            off = int(off_s, 0)
        except ValueError:
            off = -1
        if not sep or off < 0:
            raise Refused(f"--data needs OFFSET:FILE, for example 0xC0000:firmware.bin (got {item!r})")
        parts.append((off, Path(name).read_bytes(), name))
    if not parts:
        raise Refused("give --bitstream, --data or both")
    end = 0
    for off, data, name in sorted(parts, key=lambda p: p[0]):
        if not data or off + len(data) > FLASH_SIZE:
            raise Refused(f"{name} is empty or does not fit in the 1 MB flash at 0x{off:X}")
        if off < end:
            raise Refused(f"{name} overlaps the item before it")
        end = off + len(data)

    with single_instance(), open_device(args) as dev:
        engine.require_supported(dev.identity)
        store = Store(args.store, dev.identity.mac)
        refuse_if_pending(store)
        live = snapshot(args, dev, store)
        engine.check_bootable(live, "the G1's current flash")   # proves we are reading it correctly
        target = bytearray(live)
        for off, data, _ in parts:
            target[off:off + len(data)] = data
        return run_write(args, dev, store, live, bytes(target))


def cmd_restore(args: argparse.Namespace) -> int:
    target, mac = engine.load_backup(args.file)
    engine.check_bootable(target, str(args.file))
    with single_instance(), open_device(args) as dev:
        engine.require_supported(dev.identity)
        if mac != dev.identity.mac and not args.other_device:
            raise Refused(f"this backup is from {mac or 'an unknown device'}. "
                          "Use --other-device if you really mean to put it on this one")
        store = Store(args.store, dev.identity.mac)
        had_pending = store.pending.exists()
        if not args.discard_pending:
            refuse_if_pending(store)
        live = snapshot(args, dev, store)
        if not had_pending:
            engine.check_bootable(live, "the G1's current flash")
        return run_write(args, dev, store, live, target)


def cmd_resume(args: argparse.Namespace) -> int:
    with single_instance(), open_device(args) as dev:
        store = Store(args.store, dev.identity.mac)
        if not store.pending.exists():
            raise Refused("there is no unfinished write for this G1")
        target = store.pending.read_bytes()
        if len(target) != FLASH_SIZE:
            raise Refused(f"{store.pending} is damaged; restore a full backup instead")
        live = engine.read_twice(dev, progress)
        return run_write(args, dev, store, live, target)


def main(argv: list[str] | None = None, timing: engine.Timing | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=tnp.PORT, help=argparse.SUPPRESS)
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add(name, fn, text, host=True, writes=False):
        p = sub.add_parser(name, help=text, description=text)
        p.set_defaults(fn=fn)
        if host:
            p.add_argument("host", help="IP address of the G1")
            p.add_argument("--store", type=Path, default=DEFAULT_STORE, help="backup folder (default: %(default)s)")
        if writes:
            p.add_argument("--yes", action="store_true", help="do not ask for confirmation")
            p.add_argument("--dry-run", action="store_true", help="do everything except writing")
        return p

    p = add("discover", cmd_discover, "find G1s on the network", host=False)
    p.add_argument("--subnet", help="ask every address in a range, e.g. 192.168.1.0/24 (needed on WSL2)")
    p.add_argument("--timeout", type=float, default=3.0)
    add("info", cmd_info, "show a G1's identity; changes nothing")
    p = add("backup", cmd_backup, "save the whole flash, read twice and compared")
    p.add_argument("output", type=Path, nargs="?", help="also save a copy here")
    p = add("check", cmd_check, "check a bitstream or backup file; no G1 needed", host=False)
    p.add_argument("file", type=Path)
    p = add("verify", cmd_verify, "compare the flash with a bitstream or backup file")
    p.add_argument("file", type=Path)
    p = add("write", cmd_write, "write a bitstream and/or data", writes=True)
    p.add_argument("--bitstream", type=Path, metavar="FILE", help=".bit or raw .bin")
    p.add_argument("--data", action="append", default=[], metavar="OFFSET:FILE",
                   help="extra data, e.g. 0xC0000:firmware.bin (repeatable)")
    p = add("restore", cmd_restore, "put a full backup back", writes=True)
    p.add_argument("file", type=Path)
    p.add_argument("--other-device", action="store_true", help="allow a backup from a different G1")
    p.add_argument("--discard-pending", action="store_true", help="give up on an unfinished write")
    add("resume", cmd_resume, "finish a write that was interrupted", writes=True)

    args = ap.parse_args(argv)
    args.timing = timing
    try:
        return args.fn(args)
    except (Refused, bitstream.BitstreamError) as e:
        log(f"\nREFUSED: {e}")
    except tnp.LinkError as e:
        log(f"\nERROR: {e}")
    except (OSError, ValueError) as e:
        log(f"\nERROR: {e}")
    except KeyboardInterrupt:
        log("\nStopped.")
    return EXIT_REFUSED


if __name__ == "__main__":
    sys.exit(main())
