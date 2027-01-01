# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""Validate Spartan-3E bitstreams for the Pano Logic G1 (XC3S1600E).

The checks walk the configuration packets the way the FPGA does, including its
CRC-16, so a truncated, corrupt or wrong-chip file is rejected before any erase.
"""
from __future__ import annotations

import struct
from dataclasses import dataclass

SYNC = b"\xaa\x99\x55\x66"
IDCODE_XC3S1600E = 0x01C3A093
IDCODE_MASK = 0x0FFFFFFF  # the top 4 bits are the silicon revision
PART_PREFIX = "3s1600e"

REG_CRC, REG_FDRI, REG_CMD, REG_COR, REG_IDCODE = 0, 2, 4, 9, 14
CMD_START, CMD_RCRC, CMD_DESYNC = 5, 7, 13


class BitstreamError(ValueError):
    """The data is not a bitstream that a G1 can boot from flash."""


@dataclass
class BitstreamInfo:
    idcode: int
    length: int        # bytes from the start of the data to the end of the DESYNC command
    crc_checks: int    # number of embedded CRCs that were checked


def _crc_byte(crc: int) -> int:
    for _ in range(8):
        crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


_CRC_TABLE = [_crc_byte(b) for b in range(256)]


def _crc_word(crc: int, reg: int, word: int) -> int:
    """CRC-16 (0x8005) over 32 data bits then 5 register-address bits, LSB first."""
    t = _CRC_TABLE
    crc = (crc >> 8) ^ t[(crc ^ word) & 0xFF]
    crc = (crc >> 8) ^ t[(crc ^ (word >> 8)) & 0xFF]
    crc = (crc >> 8) ^ t[(crc ^ (word >> 16)) & 0xFF]
    crc = (crc >> 8) ^ t[(crc ^ (word >> 24)) & 0xFF]
    for i in range(5):
        crc = (crc >> 1) ^ (0xA001 if (crc ^ (reg >> i)) & 1 else 0)
    return crc


def strip_bit_header(data: bytes) -> bytes:
    """Return the raw configuration data from a Xilinx .bit file; pass raw data through."""
    if data[:2] != b"\x00\x09" or len(data) < 16:
        return data
    pos = 2 + 9 + 2
    while pos + 3 <= len(data):
        key = data[pos:pos + 1]
        if key == b"e":
            if pos + 5 > len(data):
                break
            size = struct.unpack_from(">I", data, pos + 1)[0]
            body = data[pos + 5:pos + 5 + size]
            if len(body) != size:
                raise BitstreamError(f".bit file is truncated: header says {size} bytes, found {len(body)}")
            return body
        size = struct.unpack_from(">H", data, pos + 1)[0]
        value = data[pos + 3:pos + 3 + size].rstrip(b"\x00").decode("ascii", "replace")
        if key == b"b" and not value.lower().startswith(PART_PREFIX):
            raise BitstreamError(f"built for {value!r}, but the G1 needs {PART_PREFIX}")
        pos += 3 + size
    raise BitstreamError("malformed .bit header")


def validate(data: bytes) -> BitstreamInfo:
    """Check that `data` starts with a complete, intact G1 bitstream that boots from SPI flash."""
    start = data[:256].find(SYNC)
    if start < 0:
        raise BitstreamError("no Xilinx sync word near the start")
    pos, end = start + 4, len(data)
    crc = checks = 0
    idcode = None
    started = wrote_frames = False

    def word() -> int:
        nonlocal pos
        if pos + 4 > end:
            raise BitstreamError("truncated: data ends before the DESYNC command")
        pos += 4
        return struct.unpack_from(">I", data, pos - 4)[0]

    def check(expected: int) -> None:
        nonlocal crc, checks
        if expected != crc:
            raise BitstreamError(f"CRC mismatch before byte {pos}: file is corrupt")
        crc = 0
        checks += 1

    while True:
        hdr = word()
        if hdr >> 29 != 1:
            raise BitstreamError(f"unexpected packet 0x{hdr:08X} at byte {pos - 4}")
        op, reg, count = (hdr >> 27) & 3, (hdr >> 13) & 0x1F, hdr & 0x7FF
        if op == 0:
            continue
        if op != 2:
            raise BitstreamError(f"unexpected packet 0x{hdr:08X} at byte {pos - 4}")
        if reg == REG_FDRI and count == 0:
            hdr = word()
            if hdr >> 29 != 2:
                raise BitstreamError(f"unexpected packet 0x{hdr:08X} at byte {pos - 4}")
            count = hdr & 0x07FFFFFF
        if pos + 4 * count > end:
            raise BitstreamError("truncated: data ends inside a packet")
        words = struct.unpack_from(f">{count}I", data, pos)
        pos += 4 * count

        if reg == REG_CRC:
            for w in words:
                check(w)
            continue
        for w in words:
            crc = _crc_word(crc, reg, w)
        if reg == REG_IDCODE and words:
            idcode = words[0]
            if (idcode & IDCODE_MASK) != IDCODE_XC3S1600E:
                raise BitstreamError(f"built for chip ID 0x{idcode:08X}, not the G1's XC3S1600E")
        elif reg == REG_COR and words and (words[0] >> 15) & 3 == 2:
            raise BitstreamError("built with StartupClk:JtagClk, which will not start from flash; use CCLK")
        elif reg == REG_FDRI:
            if idcode is None:
                raise BitstreamError("configuration data comes before any chip ID")
            wrote_frames = True
            check(word())
        elif reg == REG_CMD and words:
            if words[0] == CMD_RCRC:
                crc = 0
            elif words[0] == CMD_START:
                started = True
            elif words[0] == CMD_DESYNC:
                break
    if not (idcode is not None and wrote_frames and started and checks):
        raise BitstreamError("incomplete: missing chip ID, configuration data, CRC or START command")
    return BitstreamInfo(idcode, pos, checks)
