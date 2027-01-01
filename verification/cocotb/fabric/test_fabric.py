# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Random pipelined AHB traffic to the RAM, the ROM and the APB bridge, checked against a byte model."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
from common.bus import AhbManager, reset

RAM, RAM_BYTES = 0x0000_0000, 1024
ROM, ROM_BYTES = 0x1000_0000, 512
APB, APB_BYTES = 0x4000_0000, 256


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
    dut.apb_waits_i.value = 0
    bus = AhbManager(dut.clk_i, dut.req_i, dut.rsp_o)
    await reset(dut, dut.clk_i, dut.rst_ni)
    return bus


class Model:
    def __init__(self):
        self.mem = {}
        for i in range(0, ROM_BYTES, 4):
            self.write(ROM + i, 2, ~(i // 4 * 0x9E37_79B1) & 0xFFFF_FFFF)

    def write(self, addr, size, data):
        for i in range(1 << size):
            byte = addr + i
            self.mem[byte] = data >> 8 * (byte & 3) & 0xFF

    def check(self, addr, size, data):
        for i in range(1 << size):
            byte = addr + i
            got = data >> 8 * (byte & 3) & 0xFF
            assert got == self.mem[byte], f"{byte:#x}: got {got:#x}, want {self.mem[byte]:#x}"


async def fill(bus, model):
    items = [(1, base + i, 2, random.getrandbits(32))
             for base, size in ((RAM, RAM_BYTES), (APB, APB_BYTES)) for i in range(0, size, 4)]
    for item, rsp in zip(items, await bus.run(items), strict=True):
        assert not rsp.error
        model.write(*item[1:])


@cocotb.test()
async def random_traffic(dut):
    bus, model = await setup(dut), Model()
    await fill(bus, model)

    async def vary_waits():
        while True:
            await RisingEdge(dut.clk_i)
            dut.apb_waits_i.value = 130 if random.random() < 0.003 else random.choice((0, 0, 1, 3))

    cocotb.start_soon(vary_waits())
    items = []
    for _ in range(4000):
        if random.random() < 0.15:
            items.append(None)
            continue
        size = random.randrange(3)
        base, span = random.choice(((RAM, 64), (RAM, RAM_BYTES), (ROM, ROM_BYTES),
                                    (APB, APB_BYTES)))
        addr = base + (random.randrange(span) & ~((1 << size) - 1))
        write = random.getrandbits(1) if base != ROM else 0
        items.append((write, addr, size, random.getrandbits(32)))
    results = await bus.run(items)
    items = [item for item in items if item is not None]
    assert len(results) == len(items)
    for item, rsp in zip(items, results, strict=True):
        assert not rsp.error
        write, addr, size, data = item
        if write:
            model.write(addr, size, data)
        else:
            model.check(addr, size, rsp.data)


@cocotb.test()
async def read_after_write(dut):
    """The RAM's one-cycle conflict, with every pair of byte lanes."""
    bus, model = await setup(dut), Model()
    await fill(bus, model)
    for lane in range(4):
        data = random.getrandbits(32)
        items = [(1, 0x20 + lane, 0, data), (0, 0x20, 2, 0), (1, 0x24, 2, data), (0, 0x20, 2, 0),
                 (0, 0x24, 2, 0)]
        for (write, addr, size, wdata), rsp in zip(items, await bus.run(items), strict=True):
            if write:
                model.write(addr, size, wdata)
            else:
                model.check(addr, size, rsp.data)


@cocotb.test()
async def errors(dut):
    """Unmapped addresses, the ends of the memories, ROM writes and APB errors, mixed with good
    accesses."""
    bus, model = await setup(dut), Model()
    await fill(bus, model)
    bad = [0x2000_0000, 0x4001_0000, 0xFFFF_FFFC, RAM + RAM_BYTES, 0x0FFF_FFFC, APB + 0xF000,
           ROM + ROM_BYTES, 0x1FFF_FFFC]
    items = []
    for _ in range(200):
        good = random.random() < 0.5
        # Anywhere in the region that answers with an error, and in the rest of the APB, which repeats itself
        bad[5] = APB + 0xF000 + 4 * random.randrange(1024)
        mirror = APB + 0x40 + 0x100 * random.randrange(0xF0)
        addr = random.choice((RAM + 0x40, ROM + 0x40, APB + 0x40, mirror)) if good else random.choice(bad)
        items.append((random.getrandbits(1), addr, 2, random.getrandbits(32)))
    for (write, addr, size, data), rsp in zip(items, await bus.run(items), strict=True):
        wrong = addr in bad or addr >= APB + 0xF000 or (write and addr == ROM + 0x40)
        if APB <= addr < APB + 0xF000:
            addr = APB + (addr & 0xFF)
        assert rsp.error == wrong, f"{addr:#x} write={write} error={rsp.error}"
        if not wrong:
            if write:
                model.write(addr, size, data)
            else:
                model.check(addr, size, rsp.data)
