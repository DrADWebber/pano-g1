# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Ethernet frames on MII signals, for the packed structs mii_rx_t and mii_tx_t."""

import dataclasses
import zlib

from cocotb.queue import Queue
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.utils import get_sim_time

PREAMBLE = [5] * 15 + [0xD]


def fcs(frame):
    return zlib.crc32(frame).to_bytes(4, "little")


def nibbles(data):
    return [n for byte in data for n in (byte & 0xF, byte >> 4)]


class MiiSource:
    """Plays the PHY's receive side: drives {dv, er, d[3:0]}."""

    def __init__(self, clk, signal):
        self._clk, self._signal = clk, signal
        signal.value = 0

    async def send(self, frame, *, bad_fcs=False, error_at=None, stray_nibble=False,
                   preamble=None, raw=False, gap=24):
        """error_at raises the error signal at that nibble. raw sends the bytes without an FCS."""
        body = nibbles(frame if raw else frame + fcs(frame))
        if bad_fcs:
            body[-1] ^= 1
        if stray_nibble:
            body.append(0xA)
        start = PREAMBLE if preamble is None else preamble
        for i, nibble in enumerate(start + body):
            await FallingEdge(self._clk)
            self._signal.value = 0x20 | (0x10 if error_at == i - len(start) else 0) | nibble
        await FallingEdge(self._clk)
        self._signal.value = 0
        for _ in range(gap):
            await FallingEdge(self._clk)


@dataclasses.dataclass
class Received:
    frame: bytes     # without the check sequence
    good: bool
    gap: int         # idle clocks before this frame


class MiiSink:
    """Plays the PHY's transmit side: reads {en, d[3:0]}."""

    def __init__(self, clk, signal):
        self._clk, self._signal = clk, signal
        self.frames = Queue()

    async def run(self):
        ended = previous = 0
        while True:
            # Sleep between frames. Waking on every clock makes the simulation far slower.
            while not int(self._signal.value) & 0x10:
                await self._signal.value_change
            await RisingEdge(self._clk)
            began = get_sim_time("ps")
            value = int(self._signal.value)
            seen = []
            while value & 0x10:
                seen.append(value & 0xF)
                await RisingEdge(self._clk)
                value = int(self._signal.value)
            if not seen:        # a reset ended the frame before the first clock
                continue
            clock = (get_sim_time("ps") - began) / len(seen)
            # If the clock changed between the frames, this may be too much. eth_tx_props counts the clocks.
            gap = round((began - ended) / min(clock, previous or clock))
            previous = clock
            ended = get_sim_time("ps")
            body = seen[len(PREAMBLE):]
            data = bytes(a | b << 4 for a, b in zip(body[::2], body[1::2], strict=False))
            good = (seen[:len(PREAMBLE)] == PREAMBLE and len(body) % 2 == 0
                    and len(data) >= 64 and fcs(data[:-4]) == data[-4:])
            self.frames.put_nowait(Received(data[:-4], good, gap))
