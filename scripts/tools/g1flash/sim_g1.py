# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""A simulated stock G1 with realistic flash behaviour and a faulty network, for testing.

It never resends a lost reply, and its flash behaves like a real chip: programming can only
clear bits, erases take time, and reads during an erase return all ones.
"""
from __future__ import annotations

import random
import select
import socket
import struct
import threading
import time

import tnp


class SimG1:
    def __init__(self, flash: bytes, mac: str = "00:1c:02:63:71:62", rev: int = 0x0004000E,
                 loss: float = 0.0, dup: float = 0.0, reorder: float = 0.0, erase_s: float = 0.0, seed: int = 1):
        self.flash = bytearray(flash)
        self.mac, self.rev = bytes.fromhex(mac.replace(":", "")), rev
        self.loss, self.dup, self.reorder, self.erase_s = loss, dup, reorder, erase_s
        self.rng = random.Random(seed)
        self.unlocked = False
        self.spi_addr = 0
        self.busy_until = 0.0
        self.erases: list[int] = []
        self.writes = self.locked_writes = self.sessions = 0
        self.fail_erase: dict[int, int] = {}     # sector -> how many erases to ignore
        self.flip_write_at: set[int] = set()     # write counts that store a wrong bit
        self.flip_read: dict[int, int] = {}      # word address -> how many reads to corrupt
        self.offline_after_writes: int | None = None
        self.on_write = None
        self.rx, self.tx, self.peer = 0, 100, None
        self.held: list[tuple[bytes, tuple]] = []
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.port = self.sock.getsockname()[1]
        self.stop = False
        self.error: Exception | None = None
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def close(self) -> None:
        self.stop = True
        self.thread.join(5)
        self.sock.close()
        if self.error:
            raise self.error

    def _run(self) -> None:
        try:
            while not self.stop:
                if select.select([self.sock], [], [], 0.02)[0]:
                    pkt, src = self.sock.recvfrom(4096)
                    if self.offline_after_writes is not None and self.writes >= self.offline_after_writes:
                        continue
                    if self.rng.random() < self.loss:
                        continue
                    for _ in range(2 if self.rng.random() < self.dup else 1):
                        self._handle(pkt, src)
                elif self.held:
                    self._flush()
        except Exception as e:
            self.error = e

    def _flush(self) -> None:
        for p, a in self.held:
            self.sock.sendto(p, a)
        self.held.clear()

    def _send(self, flags: int, seq: int, dst: tuple, payload: bytes = b"") -> None:
        pkt = tnp.pack_header(flags, seq, self.rx) + payload
        if self.rng.random() < self.loss:
            return
        if self.rng.random() < self.reorder:
            self.held.append((pkt, dst))
            return
        self.sock.sendto(pkt, dst)
        if self.rng.random() < self.dup:
            self.sock.sendto(pkt, dst)
        self._flush()

    def _handle(self, pkt: bytes, src: tuple) -> None:
        flags, seq, _, payload = tnp.unpack_header(pkt)
        if flags & tnp.DGRAM:
            for op, addr, tid, _ in tnp.unpack_messages(payload):
                if op == tnp.CFG_READ:
                    self._send(tnp.DGRAM, 0, src, tnp.pack_message(tnp.CFG_READ_RESP, addr, tid, self._config(addr)))
        elif flags & tnp.SYN:
            self.rx, self.tx, self.peer = seq, 100, src
            self.sessions += 1
            self._send(tnp.SYN | tnp.ACK, self.tx, src)
        elif flags & tnp.RST:
            if src == self.peer:
                self.peer = None
        elif src != self.peer:
            self._send(tnp.RST, 0, src)
        elif payload:
            reply = b""
            if tnp.seq_diff(seq, self.rx) == 1:
                self.rx = seq
                for m in tnp.unpack_messages(payload):
                    reply += self._access(*m)
            if reply:
                self.tx = (self.tx + 1) & 0xFFF
            self._send(tnp.ACK, self.tx, src, reply)

    def _config(self, addr: int) -> int:
        return {0: 0x00050000, 1: self.rev, 0x10: struct.unpack(">H", self.mac[:2])[0],
                0x11: struct.unpack(">I", self.mac[2:])[0]}.get(addr, 0)

    def _access(self, op: int, addr: int, tid: int, value: int | None) -> bytes:
        busy = time.monotonic() < self.busy_until
        off = self.spi_addr * 4
        if op == tnp.CFG_READ:
            return tnp.pack_message(tnp.CFG_READ_RESP, addr, tid, self._config(addr))
        if op == tnp.MEM_READ:
            v = 0xFFFFFFFF
            if addr == tnp.REG_SPI_DATA and not busy:
                v = struct.unpack_from(">I", self.flash, off)[0]
                if self.flip_read.get(self.spi_addr, 0):
                    self.flip_read[self.spi_addr] -= 1
                    v ^= 0x100
            return tnp.pack_message(tnp.MEM_READ_RESP, addr, tid, v)
        if op == tnp.MEM_WRITE:
            if addr == tnp.REG_SPI_UNLOCK:
                self.unlocked = bool(value & 1)
            elif addr == tnp.REG_SPI_ADDR:
                self.spi_addr = value & 0x3FFFF
            elif addr in (tnp.REG_SPI_ERASE, tnp.REG_SPI_DATA) and not self.unlocked:
                self.locked_writes += 1
            elif addr == tnp.REG_SPI_ERASE and not busy:
                n = off >> 16
                self.erases.append(n)
                if self.fail_erase.get(n, 0):
                    self.fail_erase[n] -= 1
                else:
                    self.flash[n << 16:(n + 1) << 16] = b"\xff" * 0x10000
                    self.busy_until = time.monotonic() + self.erase_s
            elif addr == tnp.REG_SPI_DATA and not busy:
                self.writes += 1
                if self.writes in self.flip_write_at:
                    value ^= 1 << 5
                old = struct.unpack_from(">I", self.flash, off)[0]
                struct.pack_into(">I", self.flash, off, old & value)
                if self.on_write:
                    self.on_write(self)
        return b""
