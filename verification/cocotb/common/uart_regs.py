# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""16550 register addresses and bits, and helpers shared by the cocotb and pyuvm UART tests."""

RBR = THR = DLL = 0x00
IER = DLM = 0x04
IIR = FCR = 0x08
LCR, MCR, LSR, MSR, SCR = 0x0C, 0x10, 0x14, 0x18, 0x1C
DLF = 0xC0

LSR_DR, LSR_OE, LSR_PE, LSR_FE, LSR_BI = 0x01, 0x02, 0x04, 0x08, 0x10
LSR_THRE, LSR_TEMT, LSR_FIFOERR = 0x20, 0x40, 0x80
IIR_NONE, IIR_THRE, IIR_DATA, IIR_LINE, IIR_TIMEOUT = 0x1, 0x2, 0x4, 0x6, 0xC
CLK_NS = 40


def divisor(baud, clock=25_000_000):
    """The integer and fractional divisor, computed as Zephyr's ns16550 driver does."""
    scaled = (clock * 64 + baud * 8) // (baud * 16)
    return scaled // 64, scaled % 64


def lcr_value(bits=8, parity=None, stop=1):
    parity_bits = {None: 0x00, "odd": 0x08, "even": 0x18, "mark": 0x28, "space": 0x38}[parity]
    return (bits - 5) | (0x04 if stop == 2 else 0) | parity_bits


async def configure(bus, div, frac=0, bits=8, parity=None, stop=1, fifo=True, trigger=0):
    """Set up the UART and return the length of a bit in nanoseconds."""
    lcr = lcr_value(bits, parity, stop)
    await bus.write(DLF, frac)
    await bus.write(LCR, 0x80 | lcr)
    await bus.write(DLL, div & 0xFF)
    await bus.write(DLM, div >> 8)
    await bus.write(LCR, lcr)
    await bus.write(FCR, (trigger << 6 | 0x7) if fifo else 0)
    return 16 * (div + frac / 64) * CLK_NS
