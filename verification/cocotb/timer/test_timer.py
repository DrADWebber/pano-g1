# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""RISC-V machine timer: counting, 32-bit access to 64-bit registers, and the interrupt."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge
from common.bus import ApbManager, reset
from common.regcheck import check_registers

MTIME, MTIMEH, CMP, CMPH = 0x0, 0x4, 0x8, 0xC


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
    bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
    await reset(dut, dut.clk_i, dut.rst_ni)
    return bus


@cocotb.test()
async def reset_values(dut):
    bus = await setup(dut)
    assert await bus.read(MTIMEH) == 0
    assert await bus.read(CMP) == 0xFFFF_FFFF
    assert await bus.read(CMPH) == 0xFFFF_FFFF
    assert int(dut.irq_o.value) == 0


@cocotb.test()
async def counts_every_cycle(dut):
    bus = await setup(dut)
    first = await bus.read(MTIME)
    await ClockCycles(dut.clk_i, 1000)
    # Reads are 3 cycles apart at the same phase, and the wait adds 1000 or 1001.
    assert await bus.read(MTIME) - first in range(1002, 1005)


@cocotb.test()
async def carry_into_high_word(dut):
    bus = await setup(dut)
    await bus.write(MTIMEH, 5)
    await bus.write(MTIME, 0xFFFF_FFF8)
    await ClockCycles(dut.clk_i, 20)
    assert await bus.read(MTIMEH) == 6
    assert await bus.read(MTIME) < 40


@cocotb.test()
async def every_carry(dut):
    """Each bit follows from those below it, up to the overflow of all 64."""
    bus = await setup(dut)
    for bit in range(4, 65):
        start = (1 << bit) - 4
        await bus.write(MTIME, 0)
        await bus.write(MTIMEH, start >> 32)
        await bus.write(MTIME, start & 0xFFFF_FFFF)
        await ClockCycles(dut.clk_i, 6)
        now = await bus.read(MTIMEH) << 32 | await bus.read(MTIME)
        assert now - start & (1 << 64) - 1 in range(6, 20), f"bit {bit}: {now:#x}"


@cocotb.test()
async def interrupt_time(dut):
    """The interrupt rises when mtime reaches mtimecmp, and falls when mtimecmp moves on."""
    bus = await setup(dut)
    for _ in range(20):
        now = await bus.read(MTIME)
        delay = random.randrange(20, 200)
        await bus.write(CMPH, 0xFFFF_FFFF)
        await bus.write(CMP, now + delay)
        await bus.write(CMPH, 0)
        assert int(dut.irq_o.value) == 0
        while not int(dut.irq_o.value):
            await FallingEdge(dut.clk_i)
        assert (await bus.read(MTIME)) - (now + delay) in range(0, 5)
        await bus.write(CMPH, 0xFFFF_FFFF)
        await ClockCycles(dut.clk_i, 2)
        assert int(dut.irq_o.value) == 0


@cocotb.test()
async def compare_uses_64_bits(dut):
    bus = await setup(dut)
    await bus.write(CMP, 0)
    await bus.write(CMPH, 1)
    await ClockCycles(dut.clk_i, 10)
    assert int(dut.irq_o.value) == 0
    await bus.write(MTIMEH, 1)
    await ClockCycles(dut.clk_i, 3)
    assert int(dut.irq_o.value) == 1


@cocotb.test()
async def byte_strobes(dut):
    bus = await setup(dut)
    await bus.write(CMP, 0x11223344)
    await bus.write(CMP, 0xAABBCCDD, strb=0b0101)
    assert await bus.read(CMP) == 0x11BB33DD
    await bus.write(0x10, 0)  # beyond the last register
    assert await bus.read(CMP) == 0x11BB33DD
    assert await bus.read(0x10) == 0


@cocotb.test()
async def register_map(dut):
    await check_registers(dut, "timer")
