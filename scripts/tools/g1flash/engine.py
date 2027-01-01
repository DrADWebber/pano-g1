# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""Safe reading and writing of a G1's 1 MB configuration flash.

The G1 holds a single bitstream, so there is no fallback image. The running design stays
loaded until power is lost, though, so a failed write can be repaired as long as the G1
stays powered. Everything here is arranged around that:

* nothing is erased until the complete final image has been built and validated;
* the current contents are read twice, compared and saved first;
* the final image is saved as "pending" before the first erase, so a crashed or
  interrupted run can always be finished with `resume`.
"""
from __future__ import annotations

import hashlib
import json
import os
import struct
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import bitstream
import tnp

FLASH_SIZE = 0x100000
SECTOR = 0x10000
PAGE = 0x100
SECTORS = FLASH_SIZE // SECTOR
BLANK_SECTOR = b"\xff" * SECTOR
MIN_FPGA_REV = 0x3000D      # PanoTune: 0x3000C and older use a different flash controller


class Refused(Exception):
    """A safety check failed. The flash has not been changed by this run."""


class Incomplete(Exception):
    """The flash is partly written. The device must stay powered until this is fixed."""


@dataclass
class Timing:
    erase_s: float = 3.0     # M25P80 worst-case sector erase
    page_s: float = 0.010    # worst case is 5 ms
    reply_s: float = 1.5
    retry_pause_s: float = 1.0


@dataclass(frozen=True)
class Identity:
    board_id: int
    fpga_rev: int
    mac: str


def write_file(path: Path, data: bytes) -> None:
    """Write so that `path` holds either the old or the complete new contents."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".part")
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def sector_data(image: bytes, n: int) -> bytes:
    return image[n * SECTOR:(n + 1) * SECTOR]


def differing(a: bytes, b: bytes) -> list[int]:
    return [n for n in range(SECTORS) if sector_data(a, n) != sector_data(b, n)]


class Device:
    """A G1 running the stock firmware. Reconnects as needed, always to the same unit."""

    def __init__(self, host: str, port: int = tnp.PORT, timing: Timing | None = None, attempts: int = 6):
        self.host, self.port = host, port
        self.timing = timing or Timing()
        self.attempts = attempts
        self.session: tnp.Session | None = None
        self.identity: Identity | None = None
        self._retry(self._open)

    def close(self) -> None:
        if self.session:
            self.session.close()
            self.session = None

    def __enter__(self) -> Device:
        return self

    def __exit__(self, *exc) -> None:
        self.close()

    def _open(self) -> tnp.Session:
        if self.session is None:
            s = tnp.Session(self.host, self.port, self.timing.reply_s)
            try:
                board, rev, hi, lo = s.read_config(
                    tnp.CFG_BOARD_ID, tnp.CFG_FPGA_REV, tnp.CFG_MAC_HI, tnp.CFG_MAC_LO)
            except BaseException:
                s.close()
                raise
            mac = struct.pack(">HI", hi & 0xFFFF, lo).hex(":")
            ident = Identity(board, rev, mac)
            if self.identity is None:
                self.identity = ident
            elif ident != self.identity:
                s.close()
                raise Refused(f"{self.host} is now a different device ({mac}, was {self.identity.mac})")
            self.session = s
        return self.session

    def _retry(self, fn: Callable):
        """Run fn(), reconnecting after link errors."""
        for attempt in range(1, self.attempts + 1):
            try:
                return fn()
            except tnp.LinkError:
                self.close()
                if attempt == self.attempts:
                    raise
                time.sleep(self.timing.retry_pause_s * min(attempt, 5))

    def lock(self, locked: bool) -> None:
        self._open().write_register(tnp.REG_SPI_UNLOCK, 0 if locked else 1)

    def try_lock(self) -> None:
        try:
            self.lock(True)
        except tnp.LinkError:
            self.close()

    def read(self, offset: int, size: int, batch: int = 32,
             progress: Callable[[int], None] | None = None) -> bytes:
        out = bytearray()
        while len(out) < size:
            count = min(batch, (size - len(out)) // 4)
            addr = (offset + len(out)) // 4
            words = self._retry(lambda: self._open().read_flash_words(addr, count))
            out += struct.pack(f">{count}I", *words)
            if progress:
                progress(len(out))
        return bytes(out)

    def _program_pages(self, offset: int, data: bytes) -> None:
        s = self._open()
        for p in range(0, len(data), PAGE):
            page = data[p:p + PAGE]
            if page == b"\xff" * PAGE:
                continue
            for i, w in enumerate(struct.unpack(f">{PAGE // 4}I", page)):
                s.write_flash_word((offset + p) // 4 + i, w)
            time.sleep(self.timing.page_s)

    def _write_sector_once(self, offset: int, data: bytes) -> str | None:
        """Erase, program and read back one sector. Returns a problem, or None if it is right."""
        self.lock(False)
        self._open().start_erase(offset // 4)
        # A busy flash chip can read as all ones, which looks erased. Wait out the worst
        # case first instead of polling for blank.
        time.sleep(self.timing.erase_s)
        if self.read(offset, SECTOR) != BLANK_SECTOR:
            return "sector did not erase"
        self.lock(False)             # the read may have reconnected
        self._program_pages(offset, data)
        got = self.read(offset, SECTOR)
        if got != data:
            bad = sum(got[i:i + 4] != data[i:i + 4] for i in range(0, SECTOR, 4))
            return f"{bad} words read back wrong"
        return None

    def write_sector(self, n: int, data: bytes, log: Callable[[str], None]) -> None:
        problem = ""
        for attempt in range(1, self.attempts + 1):
            try:
                result = self._write_sector_once(n * SECTOR, data)
                if result is None:
                    return
                problem = result
            except tnp.LinkError as e:
                problem = str(e)
                self.close()
                time.sleep(self.timing.erase_s)   # an erase may still be running
            log(f"  sector {n:2d}: attempt {attempt} of {self.attempts} failed: {problem}")
        raise Incomplete(f"sector {n} failed {self.attempts} times: {problem}")


class Store:
    """Per-device folder holding backups and any unfinished write."""

    def __init__(self, root: Path, mac: str):
        self.dir = root / mac.replace(":", "")
        self.pending = self.dir / "pending.bin"

    def save_backup(self, data: bytes, ident: Identity, extra_copy: Path | None = None) -> Path:
        stamp = time.strftime("%Y%m%d-%H%M%S")
        path = self.dir / f"{stamp}.bin"
        i = 1
        while path.exists():
            path = self.dir / f"{stamp}-{i}.bin"
            i += 1
        for p in filter(None, (path, extra_copy)):
            write_file(p, data)
            meta = {"mac": ident.mac, "board_id": f"0x{ident.board_id:08X}",
                    "fpga_rev": f"0x{ident.fpga_rev:08X}", "size": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(), "saved": stamp}
            write_file(p.with_name(p.name + ".json"), json.dumps(meta, indent=2).encode() + b"\n")
        return path


def load_backup(path: Path) -> tuple[bytes, str | None]:
    """Read a full backup. Returns (data, mac), with mac None if there is no .json file."""
    data = path.read_bytes()
    if len(data) != FLASH_SIZE:
        raise Refused(f"{path} is {len(data)} bytes; a full backup is {FLASH_SIZE}")
    side = path.with_name(path.name + ".json")
    if not side.exists():
        return data, None
    try:
        meta = json.loads(side.read_text())
        sha, mac = meta["sha256"], meta["mac"]
    except (ValueError, KeyError, TypeError):
        raise Refused(f"{side} is damaged") from None
    if hashlib.sha256(data).hexdigest() != sha:
        raise Refused(f"{path} does not match the checksum saved with it")
    return data, mac


def check_bootable(image: bytes, what: str) -> bitstream.BitstreamInfo:
    try:
        return bitstream.validate(image)
    except bitstream.BitstreamError as e:
        raise Refused(f"{what} does not hold a bootable G1 bitstream: {e}") from None


def read_twice(dev: Device, progress: Callable[[str, int, int], None]) -> bytes:
    """Read the whole flash twice, split differently each time, and require a match."""
    first = dev.read(0, FLASH_SIZE, 32, lambda n: progress("Reading", n, FLASH_SIZE))
    second = dev.read(0, FLASH_SIZE, 29, lambda n: progress("Re-reading", n, FLASH_SIZE))
    if first != second:
        raise Refused(f"two reads of the flash differ in sectors {differing(first, second)}; "
                      "the link or the flash is unreliable")
    return first


def require_supported(ident: Identity) -> None:
    if ident.fpga_rev < MIN_FPGA_REV:
        raise Refused(f"stock firmware revision 0x{ident.fpga_rev:08X} is too old for this tool")


def test_write_path(dev: Device, live: bytes, target: bytes, log: Callable[[str], None]) -> None:
    """Prove that erase and program work on an unused sector before touching a used one."""
    spare = [n for n in range(SECTORS)
             if sector_data(live, n) == BLANK_SECTOR == sector_data(target, n)]
    if not spare:
        log("No unused sector is available, so skipping the trial write.")
        return
    n = spare[-1]
    log(f"Trial write on unused sector {n}...")
    pattern = bytes((i * 7 + (i >> 8) * 13) & 0xFF for i in range(4 * PAGE))
    try:
        dev.write_sector(n, pattern + BLANK_SECTOR[len(pattern):], log)
        dev.write_sector(n, BLANK_SECTOR, log)
    except Incomplete as e:
        dev.try_lock()
        raise Refused(f"trial write failed ({e}). The sectors in use were not touched") from None


def write_image(dev: Device, store: Store, live: bytes, target: bytes,
                log: Callable[[str], None], progress: Callable[[str, int, int], None],
                should_stop: Callable[[], bool] = lambda: False) -> int:
    """Make the flash match `target`. Returns the number of sectors rewritten."""
    check_bootable(target, "the final image")
    todo = differing(live, target)
    if todo:
        test_write_path(dev, live, target, log)
        if should_stop():
            raise Refused("stopped before changing any sector in use")
        write_file(store.pending, target)
        try:
            # Highest first, so problems show up before the start of the bitstream is erased.
            for i, n in enumerate(reversed(todo), 1):
                log(f"Writing sector {n:2d} ({i} of {len(todo)})...")
                dev.write_sector(n, sector_data(target, n), log)
                if should_stop() and i < len(todo):
                    raise Incomplete("stopped on request")
            final = dev.read(0, FLASH_SIZE, 32, lambda n: progress("Verifying", n, FLASH_SIZE))
            if final != target:
                raise Incomplete(f"final check found differences in sectors {differing(final, target)}")
        except Incomplete:
            raise
        except BaseException as e:
            raise Incomplete(f"{type(e).__name__}: {e}") from e
        finally:
            dev.try_lock()
    store.pending.unlink(missing_ok=True)
    return len(todo)
