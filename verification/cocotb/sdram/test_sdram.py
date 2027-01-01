# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The instruction and data caches in front of the SDRAM controller."""

import random
import statistics

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge
from common.bus import AhbManager, reset

BASE = 0x8000_0000
CACHE = 1024                # as in sdram_tb
ROW = 1 << 13               # two addresses this far apart are in different rows of one bank


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.data = AhbManager(dut.clk_i, dut.dreq_i, dut.drsp_o)
        self.code = AhbManager(dut.clk_i, dut.ireq_i, dut.irsp_o)
        self.mem = {}       # what each byte should be
        self.fills = self.data_fills = 0

    async def start(self, swap=0):
        self.dut.swap_i.value = swap
        cocotb.start_soon(Clock(self.dut.clk_i, 40, "ns").start(start_high=False))
        self.dut.flush_i.value = self.dut.busy_i.value = 0
        await reset(self.dut, self.dut.clk_i, self.dut.rst_ni)
        cocotb.start_soon(self._count_fills())

    async def _count_fills(self):
        while True:
            await FallingEdge(self.dut.clk_i)
            self.fills += int(self.dut.fill_o.value)
            self.data_fills += int(self.dut.dfill_o.value)

    def expect(self, addr, size):
        lanes = [self.mem[(addr & ~3) + i] for i in range(4)]
        mask = ((1 << (8 << size)) - 1) << 8 * (addr & 3)
        return int.from_bytes(lanes, "little") & mask, mask

    def write(self, addr, size, data):
        """Records a write, and returns the transfer that does it."""
        for i in range(1 << size):
            byte = addr + i
            self.mem[byte] = data >> 8 * (byte & 3) & 0xFF
        return 1, addr, size, data

    async def fill(self, words):
        """Random contents for these word addresses."""
        await self.data.run([self.write(a, 2, random.getrandbits(32)) for a in words])

    async def fence(self):
        """What fence.i does: waits for the writes, then empties the cache."""
        while not int(self.dut.idle_o.value):
            await FallingEdge(self.dut.clk_i)
        self.dut.flush_i.value = 1
        while True:
            await FallingEdge(self.dut.clk_i)
            if int(self.dut.flushed_o.value):
                break
        for _ in range(random.randrange(3)):
            await FallingEdge(self.dut.clk_i)
            assert int(self.dut.flushed_o.value), "it empties itself once"
        self.dut.flush_i.value = 0

    async def fetch(self, addrs):
        """Reads through the cache, and checks the data."""
        results = await self.code.run([None if a is None else (0, a, 2, 0) for a in addrs])
        for addr, rsp in zip([a for a in addrs if a is not None], results, strict=True):
            assert not rsp.error
            want, _ = self.expect(addr, 2)
            assert rsp.data == want, f"fetch {addr:#x}: {rsp.data:#x} instead of {want:#x}"

    async def clocks(self, manager, items):
        start = cocotb.utils.get_sim_time("ns")
        await manager.run(items)
        return round((cocotb.utils.get_sim_time("ns") - start) / 40)


def region(base, words):
    return [base + 4 * i for i in range(words)]


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def random_data(dut):
    """Loads and stores of every size, in any order. Many lines share a place in the cache."""
    bench = Bench(dut)
    await bench.start()
    dut.busy_i.value = 1
    words = [w for r in range(3) for b in range(2) for w in region(BASE + r * ROW + b * 0x800, 16)]
    words += region(BASE + 0x1FF_FFC0, 16)          # the end of the memory
    await bench.fill(words)
    for _ in range(40):
        items, checks = [], []
        for _ in range(100):
            if random.random() < 0.2:
                items.append(None)
                continue
            size = random.randrange(3)
            addr = random.choice(words) + (random.randrange(4) & ~((1 << size) - 1))
            if random.random() < 0.5:
                items.append(bench.write(addr, size, random.getrandbits(32)))
                checks.append(None)
            else:
                items.append((0, addr, size, 0))
                checks.append((addr, *bench.expect(addr, size)))
        # The cache has to ignore bits 30:25, which the bus has looked at already.
        items = [i and (i[0], i[1] ^ random.getrandbits(6) << 25, *i[2:]) for i in items]
        results = await bench.data.run(items)
        for check, rsp in zip(checks, results, strict=True):
            assert not rsp.error
            if check:
                addr, want, mask = check
                assert rsp.data & mask == want, f"{addr:#x}: {rsp.data & mask:#x} instead of {want:#x}"
        if random.random() < 0.3:
            # The data cache would hide a write that never got to the SDRAM. The other side shows it.
            await bench.fence()
            await bench.fetch(random.sample(words, len(words)))


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def random_fetches(dut):
    """Fetches with jumps, against lines that share a place in the cache, while the data side is busy."""
    bench = Bench(dut)
    await bench.start(swap=1)
    dut.busy_i.value = 1
    code = [w for i in range(4) for w in region(BASE + i * CACHE, 40)]
    await bench.fill(code)
    await bench.fence()
    running = True
    scratch = region(BASE + 5 * ROW, 64)

    async def other_traffic():
        while running:
            await bench.data.run([random.choice((None, (1, random.choice(scratch), 2, 1),
                                                 (0, random.choice(scratch), 2, 0))) for _ in range(20)])

    traffic = cocotb.start_soon(other_traffic())
    for _ in range(40):
        addrs, at = [], random.choice(code)
        for _ in range(100):
            if random.random() < 0.1:
                addrs.append(None)
            if random.random() < 0.15 or at + 4 not in bench.mem:
                at = random.choice(code)
            else:
                at += 4
            addrs.append(at)
        await bench.fetch(addrs)
    running = False
    await traffic


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def changed_code(dut):
    """After a fence, fetches see everything that was written before it. That holds even if the same lines
    were being fetched a moment earlier."""
    bench = Bench(dut)
    await bench.start()
    code = region(BASE, CACHE // 2)
    await bench.fill(code)
    await bench.fence()
    for _ in range(30):
        await bench.fetch(random.choices(code, k=random.randrange(1, 30)))
        for _ in range(random.randrange(3)):
            await RisingEdge(dut.clk_i)
        await bench.fill(random.sample(code, random.randrange(1, 12)))
        await bench.fence()
        await bench.fetch(random.sample(code, 60))
    # When a plain fence ends, the stores are in the SDRAM. A fetch would otherwise overtake them.
    for _ in range(20):
        await bench.fence()
        changed = random.sample(code, 4)
        await bench.fill(changed)
        while not int(dut.idle_o.value):
            await FallingEdge(dut.clk_i)
        await bench.fetch(changed[-1:])
    await bench.fence()
    # A fence empties the whole cache, not just some of it.
    await bench.fetch(code)
    before = bench.fills
    await bench.fence()
    await bench.fetch(code)
    assert bench.fills - before == CACHE // 2 * 4 // 32


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def cache_keeps_lines(dut):
    """Lines that fit are fetched once. Two lines with the same index push each other out."""
    bench = Bench(dut)
    await bench.start()
    code = region(BASE, CACHE // 4)
    other = region(BASE + CACHE, 8)
    await bench.fill(code + other)
    await bench.fence()
    await bench.fetch(code)
    assert bench.fills == CACHE // 32
    await bench.fetch(random.sample(code, len(code)))
    assert bench.fills == CACHE // 32
    await bench.fetch(other + code)
    assert bench.fills == CACHE // 32 + 2


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def data_cache(dut):
    """Loads that hit need no SDRAM, also after stores to the same line. Stores alone fetch nothing."""
    bench = Bench(dut)
    await bench.start()
    words = region(BASE, CACHE // 4)
    await bench.fill(words)
    assert bench.data_fills == 0
    for _ in range(3):
        items, checks = [], []
        for _ in range(600):
            addr = random.choice(words)
            if random.random() < 0.4:
                size = random.randrange(3)
                items.append(bench.write(addr + (random.randrange(4) & ~((1 << size) - 1)), size,
                                         random.getrandbits(32)))
                checks.append(None)
            else:
                items.append((0, addr, 2, 0))
                checks.append(bench.expect(addr, 2)[0])
        for want, rsp in zip(checks, await bench.data.run(items), strict=True):
            assert want is None or rsp.data == want, f"{rsp.data:#x} instead of {want:#x}"
        assert bench.data_fills <= CACHE // 32
    await bench.fence()
    await bench.fetch(words)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def speed(dut):
    """The times that the specification promises, leaving out the runs that a refresh delays."""
    bench = Bench(dut)
    await bench.start()
    code = region(BASE, 256)
    far = region(BASE + ROW, 8)
    await bench.fill(code + far)
    await bench.fence()

    async def usual(manager, items, prepare, choose=statistics.mode):
        times = []
        for _ in range(25):
            await manager.run(prepare + [None] * random.randrange(8, 16))
            times.append(await bench.clocks(manager, items))
        return choose(times)

    # What the bench itself takes. Each transfer adds one clock, and its wait states.
    overhead = await usual(bench.data, [None], [None])
    # A line in another bank, so that these rows stay as they are, pushes the wanted one out of the cache.
    away = region(BASE + 0x800, 1)
    await bench.fill(away)
    load = [(0, BASE, 2, 0)]
    same_row = await usual(bench.data, load, [(0, away[0], 2, 0)], min)
    other_row = await usual(bench.data, load, [(0, far[0], 2, 0)])
    dut._log.info("extra clocks: load from an open row %d, from another row %d", same_row - overhead,
                  other_row - overhead)
    assert (same_row - overhead, other_row - overhead) == (1 + 6, 1 + 8)
    # Loads that hit take one clock, and so do stores while the queue has room.
    assert await usual(bench.data, load * 20, load) == overhead + 20
    stores = [(1, BASE + 4 * i, 2, i) for i in range(4)]
    assert await usual(bench.data, stores, [(0, BASE, 2, 0)] + [None] * 60) == overhead + 4
    for item in stores:
        bench.write(*item[1:])
    # Hits have no wait states: 64 words take 64 clocks.
    await bench.fetch(code[:64])
    assert await usual(bench.code, [(0, a, 2, 0) for a in code[:64]], [None]) == overhead + 64


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def reset_in_the_middle(dut):
    """A reset at any moment leaves no trace of the traffic before it, and the memory keeps its contents."""
    bench = Bench(dut)
    await bench.start()
    words = region(BASE, 64)
    await bench.fill(words)
    await bench.fence()
    for _ in range(20):
        task = cocotb.start_soon(bench.code.run([(0, random.choice(words), 2, 0) for _ in range(20)]))
        for _ in range(random.randrange(5, 40)):
            await RisingEdge(dut.clk_i)
        task.cancel()
        bench.code._drive(None, 0)
        await ReadOnly()
        await FallingEdge(dut.clk_i)
        await reset(dut, dut.clk_i, dut.rst_ni)
        await bench.fetch(random.choices(words, k=10))
