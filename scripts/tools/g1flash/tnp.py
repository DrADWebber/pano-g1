# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""Client for the network protocol in the stock Pano Logic G1 firmware (UDP port 8321).

Packet formats and the register map come from PanoTune's tools/panoflash.py
(https://github.com/dkgrizzly/panotune, GPL-3.0-or-later, commit cff160b).

Every packet carries a sequence number and is resent until acknowledged. The device
ignores repeats, so a resend cannot erase or program twice within a session. If a reply
goes missing the caller gets a LinkError and is expected to reconnect and retry.
"""
from __future__ import annotations

import socket
import struct
import time

PORT = 8321
DISCOVER_SRC_PORT = 8320

SYN, ACK, NACK, RST, DGRAM = 0x80, 0x40, 0x20, 0x10, 0x08
CFG_READ, CFG_READ_RESP, MEM_READ, MEM_WRITE, MEM_READ_RESP = 0, 2, 3, 4, 5

CFG_BOARD_ID, CFG_FPGA_REV, CFG_MAC_HI, CFG_MAC_LO = 0x00, 0x01, 0x10, 0x11
REG_SPI_UNLOCK, REG_SPI_DATA, REG_SPI_ADDR, REG_SPI_ERASE = 0xFC, 0x5000, 0x5001, 0x5002
SPI_ADDR_GO = 0x80000000

RESEND_S = 0.2


class LinkError(Exception):
    """The device stopped answering or dropped the session. Reconnecting may help."""


def pack_header(flags: int, seq: int, ack: int) -> bytes:
    return struct.pack(">BBHHH", 1, flags, ((seq & 0xFFF) << 4) | ((ack >> 8) & 0xF), (ack & 0xFF) << 8, 0)


def unpack_header(pkt: bytes) -> tuple[int, int, int, bytes]:
    """Return (flags, seq, ack, payload)."""
    if len(pkt) < 8 or pkt[0] != 1:
        raise ValueError("not a TNP packet")
    _, flags, w1, w2, _ = struct.unpack(">BBHHH", pkt[:8])
    return flags, w1 >> 4, ((w1 & 0xF) << 8) | (w2 >> 8), pkt[8:]


def pack_message(op: int, addr: int, tid: int, value: int | None = None) -> bytes:
    """One single-word register access, wrapped for endpoint 0."""
    msg = struct.pack(">IH", (op << 28) | (addr & 0xFFFFFF), tid)
    if value is not None:
        msg += struct.pack(">I", value & 0xFFFFFFFF)
    return struct.pack(">H", len(msg)) + msg


def unpack_messages(payload: bytes) -> list[tuple[int, int, int, int | None]]:
    """Return (op, addr, tid, first word or None) for each endpoint 0 message."""
    out, pos = [], 0
    while pos + 2 <= len(payload):
        hdr = struct.unpack_from(">H", payload, pos)[0]
        size = hdr & 0x7FF
        msg = payload[pos + 2:pos + 2 + size]
        pos += 2 + size
        if hdr >> 11 or len(msg) != size or size < 6:
            continue
        w, tid = struct.unpack_from(">IH", msg)
        value = struct.unpack_from(">I", msg, 6)[0] if size >= 10 else None
        out.append((w >> 28, w & 0xFFFFFF, tid, value))
    return out


def seq_diff(a: int, b: int) -> int:
    d = (a - b) & 0xFFF
    return d - 0x1000 if d > 0x7FF else d


class Session:
    """One connection to the device."""

    def __init__(self, host: str, port: int = PORT, timeout: float = 1.5):
        try:
            self.ip = socket.gethostbyname(host)
        except OSError as e:
            raise LinkError(f"cannot resolve {host}: {e}") from None
        self.addr = (self.ip, port)
        self.timeout = timeout
        self.tx_seq = self.rx_seq = 0
        self.tid = 1
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            self._connect()
        except BaseException:
            self.sock.close()
            raise

    def close(self) -> None:
        try:
            self._send(RST, self.tx_seq)
        except LinkError:
            pass
        self.sock.close()

    def _send(self, flags: int, seq: int, payload: bytes = b"") -> None:
        try:
            self.sock.sendto(pack_header(flags, seq, self.rx_seq) + payload, self.addr)
        except OSError as e:
            raise LinkError(f"send failed: {e}") from None

    def _recv(self, until: float) -> tuple[int, int, int, bytes] | None:
        """Next valid packet from the device, or None when `until` passes."""
        while (left := until - time.monotonic()) > 0:
            self.sock.settimeout(left)
            try:
                pkt, src = self.sock.recvfrom(2048)
                if src[0] == self.ip:
                    return unpack_header(pkt)
            except (socket.timeout, ValueError):
                continue
            except ConnectionResetError:   # Windows reports ICMP "port unreachable" this way
                continue
            except OSError as e:
                raise LinkError(f"receive failed: {e}") from None
        return None

    def _connect(self) -> None:
        deadline = time.monotonic() + max(self.timeout, 2.0)
        while time.monotonic() < deadline:
            self._send(SYN, 0)
            got = self._recv(min(deadline, time.monotonic() + RESEND_S))
            if got is None:
                continue
            flags, seq, _, _ = got
            if flags & (SYN | ACK) == SYN | ACK:
                self.tx_seq, self.rx_seq = 1, seq
                self._send(ACK, self.tx_seq)
                return
            if not flags & RST:
                self._send(RST, 0)         # left over from an earlier session
        raise LinkError(f"no answer from {self.addr[0]}:{self.addr[1]}")

    def transact(self, accesses: list[tuple[int, int, int | None]]) -> list[int]:
        """Send register accesses in one packet; return the values read, in order."""
        payload, waiting, order = b"", {}, []
        for op, addr, value in accesses:
            tid, self.tid = self.tid, (self.tid + 1) & 0xFFFF
            payload += pack_message(op, addr, tid, value)
            if op in (CFG_READ, MEM_READ):
                waiting[tid] = (CFG_READ_RESP if op == CFG_READ else MEM_READ_RESP, addr)
                order.append(tid)
        seq, self.tx_seq = self.tx_seq, (self.tx_seq + 1) & 0xFFF
        results: dict[int, int] = {}
        acked = False
        deadline = time.monotonic() + self.timeout
        while time.monotonic() < deadline:
            if not acked:
                self._send(ACK, seq, payload)
            until = min(deadline, time.monotonic() + RESEND_S)
            while (got := self._recv(until)) is not None:
                flags, rseq, rack, data = got
                if flags & RST:
                    raise LinkError("device closed the session")
                if flags & SYN:
                    continue
                if flags & ACK and seq_diff(rack, seq) >= 0:
                    acked = True
                if data:
                    if seq_diff(rseq, self.rx_seq) == 1:
                        self.rx_seq = rseq
                        for op, addr, tid, value in unpack_messages(data):
                            if value is not None and waiting.get(tid) == (op, addr):
                                results[tid] = value
                    self._send(ACK, self.tx_seq)
                if acked and len(results) == len(waiting):
                    return [results[t] for t in order]
        raise LinkError("timed out waiting for the device")

    def read_config(self, *regs: int) -> list[int]:
        return self.transact([(CFG_READ, r, None) for r in regs])

    def write_register(self, addr: int, value: int) -> None:
        self.transact([(MEM_WRITE, addr, value)])

    def read_flash_words(self, word_addr: int, count: int) -> list[int]:
        accesses: list[tuple[int, int, int | None]] = []
        for a in range(word_addr, word_addr + count):
            accesses += [(MEM_WRITE, REG_SPI_ADDR, SPI_ADDR_GO | a), (MEM_READ, REG_SPI_DATA, None)]
        return self.transact(accesses)

    def write_flash_word(self, word_addr: int, value: int) -> None:
        self.transact([(MEM_WRITE, REG_SPI_ADDR, SPI_ADDR_GO | word_addr), (MEM_WRITE, REG_SPI_DATA, value)])

    def start_erase(self, word_addr: int) -> None:
        self.transact([(MEM_WRITE, REG_SPI_ADDR, SPI_ADDR_GO | word_addr), (MEM_WRITE, REG_SPI_ERASE, 0)])


def discover(targets: list[str], timeout: float = 3.0, port: int = PORT) -> dict[str, int]:
    """Ask each address (or broadcast address) to identify itself. Returns {ip: board_id}."""
    pkt = pack_header(DGRAM, 0x123, 0) + pack_message(CFG_READ, CFG_BOARD_ID, 1)
    found: dict[str, int] = {}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        try:
            s.bind(("", DISCOVER_SRC_PORT))
        except OSError:
            pass                            # in use; an ephemeral port usually works too
        end, next_send = time.monotonic() + timeout, 0.0
        while (now := time.monotonic()) < end:
            if now >= next_send:
                for t in targets:
                    try:
                        s.sendto(pkt, (t, port))
                    except OSError:
                        pass
                next_send = now + 1.0
            s.settimeout(0.1)
            try:
                data, src = s.recvfrom(2048)
                flags, _, _, payload = unpack_header(data)
            except (OSError, ValueError):
                continue
            if flags & DGRAM:
                for op, addr, _, value in unpack_messages(payload):
                    if op == CFG_READ_RESP and addr == CFG_BOARD_ID and value is not None:
                        found[src[0]] = value
    return found
