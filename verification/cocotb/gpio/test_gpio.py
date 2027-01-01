# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""GPIO registers, including the Xilinx-compatible offsets that Zephyr's driver writes."""

import random

import cocotb
from cocotb.clock import Clock
from common.bus import ApbManager, reset
from common.regcheck import check_registers

DATA, TRI, DATA2, TRI2 = 0x0, 0x4, 0x8, 0xC


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
    dut.gpio_i.value = 0
    bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
    await reset(dut, dut.clk_i, dut.rst_ni)
    return bus


@cocotb.test()
async def outputs(dut):
    bus = await setup(dut)
    assert int(dut.gpio_o.value) == 0
    for _ in range(50):
        value = random.getrandbits(32)
        await bus.write(DATA, value)
        assert int(dut.gpio_o.value) == value & 7
        assert await bus.read(DATA) == value & 7


@cocotb.test()
async def inputs(dut):
    bus = await setup(dut)
    for level in (1, 0, 1):
        dut.gpio_i.value = level
        assert await bus.read(DATA2) == level


@cocotb.test()
async def ignored_writes(dut):
    bus = await setup(dut)
    await bus.write(DATA, 5)
    await bus.write(DATA, 2, strb=0b1110)
    for addr in (TRI, DATA2, TRI2, 0x11C, 0x128):
        await bus.write(addr, 0xFFFF_FFFF)
    assert int(dut.gpio_o.value) == 5
    assert await bus.read(TRI) == 0


@cocotb.test()
async def register_map(dut):
    dut.gpio_i.value = 0
    await check_registers(dut, "gpio")
