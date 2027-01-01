# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The USB block: 32-bit accesses in two halves, addresses that move on, waiting, the interrupt and the hub's lines."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, Timer
from cocotb.utils import get_sim_time
from common.bus import ApbManager, reset
from common.regcheck import check_registers

CTRL, ADDR, DATA, I2C = 0x0, 0x4, 0x8, 0xC
IE, READY, IRQ = 1, 1 << 8, 1 << 9


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
        dut.chip_irq_ni.value = 1
        dut.scl_i.value, dut.sda_i.value = 1, 1

    async def start(self, wait=True):
        cocotb.start_soon(Clock(self.dut.clk_i, 40, "ns").start(start_high=False))
        await reset(self.dut, self.dut.clk_i, self.dut.rst_ni)
        if wait:
            await RisingEdge(self.dut.ready_o)
            await ClockCycles(self.dut.clk_i, 2)


@cocotb.test()
async def registers(dut):
    bench = Bench(dut)
    del bench
    await check_registers(dut, "usb")


@cocotb.test()
async def reads_and_writes(dut):
    """Random accesses against a model of the chip's address space"""
    bench = Bench(dut)
    await bench.start()
    regs, model, halves = bench.regs, {}, [0, 0]
    for _ in range(150):
        start, count = random.randrange(0, 0x3FF00, 4), random.choice((1, 1, 2, 8))
        if model and random.random() < 0.5:
            start = random.choice(list(model))
        await regs.write(ADDR, start)
        write = random.random() < 0.5
        for addr in range(start, start + 4 * count, 4):
            if write:
                model[addr] = random.getrandbits(32)
                assert not (await regs.write(DATA, model[addr])).error
            else:
                value = await regs.read(DATA)
                if addr in model:
                    assert value == model[addr], f"0x{addr:05x}"
            halves[write] += 2
            if random.random() < 0.2:
                await ClockCycles(dut.clk_i, random.randint(1, 40))
        if random.random() < 0.5:
            continue  # the next address comes at once, and must not disturb the last write
        # Reading the address waits for the last write.
        assert await regs.read(ADDR) == start + 4 * count
        assert int(dut.last_addr_o.value) << 1 == start + 4 * count - 2, "the upper half comes last"
    await regs.read(ADDR)
    assert [int(dut.reads_o.value), int(dut.writes_o.value)] == halves, "each access goes to the chip once"


@cocotb.test()
async def write_does_not_wait(dut):
    bench = Bench(dut)
    await bench.start()
    await bench.regs.write(ADDR, 0x300)
    start = get_sim_time("ns")
    await bench.regs.write(DATA, 1)
    assert get_sim_time("ns") - start <= 4 * 40
    await bench.regs.write(CTRL, IE)
    assert get_sim_time("ns") - start <= 8 * 40, "other registers do not wait either"
    await bench.regs.read(DATA)
    # Two halves for the write and two for the read. The specification gives 25 clocks for a pair.
    assert get_sim_time("ns") - start <= 60 * 40


@cocotb.test()
async def chip_in_reset(dut):
    """The CPU does not hang, and nothing reaches the chip."""
    bench = Bench(dut)
    await bench.start(wait=False)
    assert await bench.regs.read(CTRL) & READY == 0
    await bench.regs.write(DATA, 0x12345678)
    assert await bench.regs.read(DATA) == 0
    assert int(dut.reads_o.value) == 0 and int(dut.writes_o.value) == 0
    dut.chip_irq_ni.value = 0
    await bench.regs.write(CTRL, IE)
    await ClockCycles(dut.clk_i, 4)
    assert int(dut.irq_o.value) == 0
    await RisingEdge(dut.ready_o)
    await ClockCycles(dut.clk_i, 2)
    assert await bench.regs.read(CTRL) == IE | READY | IRQ


@cocotb.test()
async def interrupt(dut):
    bench = Bench(dut)
    await bench.start()
    for enabled in (0, IE):
        await bench.regs.write(CTRL, enabled)
        for active in (1, 0, 1):
            dut.chip_irq_ni.value = 1 - active
            await ClockCycles(dut.clk_i, 4)
            await Timer(1, "ns")
            assert int(dut.irq_o.value) == (enabled & active)
            assert bool(await bench.regs.read(CTRL) & IRQ) == bool(active)
        dut.chip_irq_ni.value = 1


@cocotb.test()
async def hub_lines(dut):
    """Both lines are open drain: a 1 lets go, and others can pull them low."""
    bench = Bench(dut)
    await bench.start()
    for ours in range(4):
        for others in range(4):
            await bench.regs.write(I2C, ours)
            dut.scl_i.value, dut.sda_i.value = others & 1, others >> 1
            await ClockCycles(dut.clk_i, 4)
            lines = ours & others
            assert (int(dut.scl_o.value), int(dut.sda_o.value)) == (lines & 1, lines >> 1)
            assert await bench.regs.read(I2C) == ours | lines << 8
