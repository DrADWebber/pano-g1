# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""UART models that work in clock cycles, so that baud rate errors are visible."""

from cocotb.triggers import FallingEdge, Timer


def frame_bits(data, bits=8, parity=None, stop=1, bad_parity=False, bad_stop=False):
    """The line levels of one frame. parity is None, 'even', 'odd', 'mark' or 'space'."""
    data &= (1 << bits) - 1
    out = [0] + [data >> i & 1 for i in range(bits)]
    if parity is not None:
        ones = bin(data).count("1") & 1
        bit = {"even": ones, "odd": ones ^ 1, "mark": 1, "space": 0}[parity]
        out.append(bit ^ int(bad_parity))
    return out + [0 if bad_stop else 1] * stop


class SerialDriver:
    def __init__(self, line, bit_ns):
        self.line, self.bit_ns = line, bit_ns
        line.value = 1

    async def send(self, data, **frame):
        for bit in frame_bits(data, **frame):
            self.line.value = bit
            await Timer(round(self.bit_ns * 1000), "ps")
        self.line.value = 1


class SerialMonitor:
    """Decodes one frame at a time by sampling the middle of each bit."""

    def __init__(self, line, bit_ns):
        self.line, self.bit_ns = line, bit_ns

    async def receive(self, bits=8, parity=None, stop=1):
        await FallingEdge(self.line)
        await Timer(round(self.bit_ns * 500), "ps")
        count = 1 + bits + (parity is not None) + stop
        levels = []
        for i in range(count):
            levels.append(int(self.line.value))
            if i != count - 1:
                await Timer(round(self.bit_ns * 1000), "ps")
        data = sum(b << i for i, b in enumerate(levels[1:1 + bits]))
        assert levels == frame_bits(data, bits, parity, stop), f"malformed frame {levels}"
        return data
