# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""SPI controller, against a model of the G1's flash chip."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from cocotb.utils import get_sim_steps, get_sim_time
from common.bus import ApbManager, reset
from common.regcheck import check_registers

SPCR, SPSR, SPDR, SPER, SPSS = 0x00, 0x04, 0x08, 0x0C, 0x10
ENABLE, CPOL, CPHA = 0x40, 0x08, 0x04
DONE, COLLISION, TX_FULL, TX_EMPTY, RX_FULL, RX_EMPTY = 0x80, 0x40, 8, 4, 2, 1
# Clock divider: (SPER, SPCR) low bits
DIVIDERS = {2: (0, 0), 4: (0, 1), 8: (1, 0), 16: (0, 2), 32: (0, 3), 64: (1, 1), 128: (1, 2),
            256: (1, 3), 512: (2, 0), 1024: (2, 1), 2048: (2, 2), 4096: (2, 3)}


class Spi:
    def __init__(self, dut):
        self.dut = dut
        self.bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)

    async def start(self, divider=2, mode=0):
        cocotb.start_soon(Clock(self.dut.clk_i, 40, "ns").start(start_high=False))
        await reset(self.dut, self.dut.clk_i, self.dut.rst_ni)
        await self.configure(divider, mode)

    async def configure(self, divider, mode=0):
        high, low = DIVIDERS[divider]
        await self.bus.write(SPER, high)
        await self.bus.write(SPCR, ENABLE | low | (CPOL if mode & 2 else 0) | (CPHA if mode & 1 else 0))

    async def transfer(self, data):
        out = []
        for byte in data:
            await self.bus.write(SPDR, byte)
            while await self.bus.read(SPSR) & RX_EMPTY:
                pass
            out.append(await self.bus.read(SPDR))
        return bytes(out)

    async def command(self, data, read=0):
        await self.bus.write(SPSS, 1)
        got = await self.transfer(bytes(data) + bytes(read))
        await self.bus.write(SPSS, 0)
        return got[len(data):]

    async def wait_ready(self):
        while (await self.command([5], 1))[0] & 1:
            pass


@cocotb.test()
async def registers(dut):
    spi = Spi(dut)
    await spi.start()
    assert await spi.bus.read(SPSR) == TX_EMPTY | RX_EMPTY
    for value in (0x4F, 0x43, 0x00):
        await spi.bus.write(SPCR, value)
        assert await spi.bus.read(SPCR) == value | 0x10
    for value in (3, 0):
        await spi.bus.write(SPER, value)
        assert await spi.bus.read(SPER) == value
    for value in (1, 0):
        await spi.bus.write(SPSS, value)
        assert await spi.bus.read(SPSS) == value
        assert int(dut.cs_no.value) == 1 - value
    assert await spi.bus.read(0x40) == 0


@cocotb.test()
async def flash_commands(dut):
    """Identify, erase, program and read, with the chip's own rules enforced by the model."""
    for divider, mode in ((2, 0), (4, 3)):
        spi = Spi(dut)
        await spi.start(divider, mode)
        assert await spi.command([0x9F], 3) == bytes.fromhex("202014")
        data = random.randbytes(16)
        for _ in range(2):
            await spi.command([0x06])
            await spi.command([0xD8, 0x05, 0, 0])
            assert (await spi.command([5], 1))[0] & 1
            await spi.wait_ready()
            assert await spi.command([3, 5, 1, 0], 16) == b"\xff" * 16
            await spi.command([0x06])
            await spi.command([0x02, 5, 1, 0, *data])
            await spi.wait_ready()
            assert await spi.command([3, 5, 1, 0], 16) == data
        await spi.command([0x02, 5, 1, 0, 0, 0, 0, 0])      # no write enable, so ignored
        assert await spi.command([3, 5, 1, 0], 16) == data


@cocotb.test()
async def clock_rates(dut):
    spi = Spi(dut)
    await spi.start()
    for divider in DIVIDERS:
        await spi.configure(divider)
        await spi.bus.write(SPDR, 0x5A)
        await RisingEdge(dut.sck_o)
        start = get_sim_time("step")
        await RisingEdge(dut.sck_o)
        assert get_sim_time("step") - start == get_sim_steps(divider * 40, "ns")
        while await spi.bus.read(SPSR) & RX_EMPTY:
            pass
        await spi.bus.read(SPDR)


@cocotb.test()
async def modes(dut):
    """Check the pins in each mode as a generic device sees them."""
    spi = Spi(dut)
    await spi.start()
    for mode in range(4):
        await spi.configure(8, mode)
        await ClockCycles(dut.clk_i, 4)
        cpol, cpha = mode >> 1, mode & 1
        assert int(dut.sck_o.value) == cpol
        seen = []

        async def watch():
            sample = RisingEdge if cpol == cpha else FallingEdge
            for _ in range(8):
                await sample(dut.sck_o)
                seen.append(int(dut.mosi_o.value))
                before = seen[-1]
                await ClockCycles(dut.clk_i, 2)     # must hold after the sampling edge
                assert int(dut.mosi_o.value) == before

        value = random.randrange(256)
        task = cocotb.start_soon(watch())
        await spi.bus.write(SPDR, value)
        await task
        assert seen == [value >> i & 1 for i in range(7, -1, -1)]
        await ClockCycles(dut.clk_i, 10)
        assert int(dut.sck_o.value) == cpol
        await spi.bus.read(SPDR)


@cocotb.test()
async def fifos(dut):
    spi = Spi(dut)
    await spi.start()
    await spi.bus.write(SPSS, 1)
    await spi.transfer([0x9F])
    # Four bytes fill the read FIFO. The transmitter then holds the rest instead of losing data.
    for _ in range(4):
        await spi.bus.write(SPDR, 0)
    await ClockCycles(dut.clk_i, 100)
    status = await spi.bus.read(SPSR)
    assert status & RX_FULL and status & TX_EMPTY and status & DONE
    for _ in range(4):
        await spi.bus.write(SPDR, 0)
    assert await spi.bus.read(SPSR) & TX_FULL
    assert not await spi.bus.read(SPSR) & COLLISION
    await spi.bus.write(SPDR, 0)
    assert await spi.bus.read(SPSR) & COLLISION
    got = []
    while len(got) < 8:
        if not await spi.bus.read(SPSR) & RX_EMPTY:
            got.append(await spi.bus.read(SPDR))
    assert bytes(got) == bytes.fromhex("2020140000000000")
    # Writing 1 clears a flag, and writing 0 leaves it alone.
    idle = TX_EMPTY | RX_EMPTY
    for value, left in ((0, DONE | COLLISION), (DONE, COLLISION), (COLLISION, 0), (0, 0)):
        await spi.bus.write(SPSR, value)
        assert await spi.bus.read(SPSR) == idle | left
    await spi.bus.write(SPSS, 0)


@cocotb.test()
async def disable_clears(dut):
    spi = Spi(dut)
    await spi.start(divider=64)
    for _ in range(3):
        await spi.bus.write(SPDR, 0xFF)
    await ClockCycles(dut.clk_i, 100)
    await spi.bus.write(SPCR, 0)
    await ClockCycles(dut.clk_i, 3)
    assert await spi.bus.read(SPSR) & (TX_EMPTY | RX_EMPTY) == TX_EMPTY | RX_EMPTY
    assert int(dut.sck_o.value) == 0
    await spi.configure(2)
    assert await spi.command([0x9F], 3) == bytes.fromhex("202014")


@cocotb.test()
async def register_map(dut):
    await check_registers(dut, "spi")
