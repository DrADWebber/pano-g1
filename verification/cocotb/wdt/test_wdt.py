# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Watchdog. The test connects its reset output to the block's own reset, as pano_soc does."""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from cocotb.utils import get_sim_time
from common.bus import ApbManager, reset
from common.regcheck import check_registers

CSR0, CSR1, TIMER, WIDTH = 0x0, 0x4, 0x8, 0xC
WRS, WDS, EN1, EN2 = 8, 4, 2, 1


class Watchdog:
    def __init__(self, dut):
        self.dut = dut
        self.resets = []
        self.bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)

    async def start(self):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
        dut.rst_ni.value = 1
        await reset(dut, dut.clk_i, dut.rst_por_ni)
        await reset(dut, dut.clk_i, dut.rst_ni)
        cocotb.start_soon(self._loop_reset())

    async def _loop_reset(self):
        while True:
            await RisingEdge(self.dut.wdt_rst_o)
            self.resets.append(get_sim_time("ns"))
            self.dut.rst_ni.value = 0
            await ClockCycles(self.dut.clk_i, 2)
            self.dut.rst_ni.value = 1


@cocotb.test()
async def off_after_reset(dut):
    wdt = Watchdog(dut)
    await wdt.start()
    assert await wdt.bus.read(CSR0) == 0
    assert await wdt.bus.read(CSR1) == 0
    await wdt.bus.write(WIDTH, 3)
    assert await wdt.bus.read(WIDTH) == 3
    await ClockCycles(dut.clk_i, 200)
    assert await wdt.bus.read(TIMER) == 0
    assert not wdt.resets


@cocotb.test()
async def expiry(dut):
    """The reset comes after two timer periods, turns the watchdog off and is remembered."""
    wdt = Watchdog(dut)
    await wdt.start()
    for width in (0, 1, 4, 9):
        await wdt.bus.write(WIDTH, width)
        start = get_sim_time("ns")
        await wdt.bus.write(CSR0, EN1 | WDS)
        await ClockCycles(dut.clk_i, (2 << width) + 10)
        assert len(wdt.resets) == 1
        assert (2 << width) <= (wdt.resets.pop() - start) / 40 <= (2 << width) + 4
        assert await wdt.bus.read(CSR0) == WRS
        assert await wdt.bus.read(WIDTH) == 31
        await wdt.bus.write(CSR0, WDS)
        assert await wdt.bus.read(CSR0) == WRS
        await wdt.bus.write(CSR0, WRS)
        assert await wdt.bus.read(CSR0) == 0


@cocotb.test()
async def feeding(dut):
    wdt = Watchdog(dut)
    await wdt.start()
    await wdt.bus.write(WIDTH, 6)
    await wdt.bus.write(CSR0, EN1 | WDS)
    await wdt.bus.write(CSR1, EN2)
    for _ in range(10):
        await ClockCycles(dut.clk_i, 100)
        assert await wdt.bus.read(CSR0) == WDS | EN1 | EN2
        await wdt.bus.write(CSR0, EN1 | WDS)
        assert await wdt.bus.read(CSR0) == EN1 | EN2
        assert await wdt.bus.read(TIMER) < 10
    # A write without the feed bit does not count.
    for _ in range(4):
        await ClockCycles(dut.clk_i, 30)
        await wdt.bus.write(CSR0, EN1)
    assert len(wdt.resets) == 1


async def near(dut, width, left):
    """Moves the timer forward to so many clocks before its end, because the long periods take minutes."""
    await FallingEdge(dut.clk_i)
    dut.timer_q.value = max((1 << width) - 1 - left, 0)


@cocotb.test()
async def every_width(dut):
    """Both expiries come at the end of the period, for each width."""
    wdt = Watchdog(dut)
    await wdt.start()
    for width in range(6, 32):
        await wdt.bus.write(WIDTH, width)
        await wdt.bus.write(CSR0, EN1 | WDS)
        for expired in (0, WDS):
            await near(dut, width, 20)
            assert await wdt.bus.read(CSR0) == EN1 | expired
            assert (1 << width) - 20 <= await wdt.bus.read(TIMER) < (1 << width)
            assert not wdt.resets
            await ClockCycles(dut.clk_i, 20)
        assert len(wdt.resets) == 1
        wdt.resets.clear()
        await wdt.bus.write(CSR0, WRS)


@cocotb.test()
async def shorter_while_running(dut):
    """A width that is set below the timer's value holds from the next feed. Until then, the timer goes all the way."""
    wdt = Watchdog(dut)
    await wdt.start()
    await wdt.bus.write(CSR0, EN1 | WDS)
    await ClockCycles(dut.clk_i, 100)
    await wdt.bus.write(WIDTH, 5)
    await ClockCycles(dut.clk_i, 100)
    assert await wdt.bus.read(CSR0) == EN1
    await near(dut, 32, 20)
    assert await wdt.bus.read(TIMER) > 0xFFFF_FFE0
    await ClockCycles(dut.clk_i, 20)
    assert await wdt.bus.read(TIMER) < 20
    await wdt.bus.write(CSR0, EN1 | WDS)
    await ClockCycles(dut.clk_i, 60)
    assert not wdt.resets
    await ClockCycles(dut.clk_i, 15)
    assert len(wdt.resets) == 1


@cocotb.test()
async def disabling(dut):
    wdt = Watchdog(dut)
    await wdt.start()
    await wdt.bus.write(WIDTH, 5)
    await wdt.bus.write(CSR0, EN1 | WDS)
    await wdt.bus.write(CSR1, EN2)
    await wdt.bus.write(CSR0, WDS)             # the second enable is still on
    await ClockCycles(dut.clk_i, 20)
    assert await wdt.bus.read(TIMER) > 0
    await wdt.bus.write(CSR1, 0)
    await ClockCycles(dut.clk_i, 200)
    assert await wdt.bus.read(CSR0) == 0
    assert not wdt.resets


@cocotb.test()
async def register_map(dut):
    dut.rst_ni.value = 1
    await check_registers(dut, "wdt", dut.rst_por_ni, dut.rst_ni)
