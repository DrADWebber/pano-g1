# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The copy engine: copies, fills and Ethernet frames, and what the CPU sees of them."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge
from common.bus import AhbManager, ApbManager, reset
from common.regcheck import check_registers

BASE = 0x8000_0000
RX, TX = 0x4000_6000, 0x4000_7000
SRC, DST, SIZE, STRIDE, FILL, CTRL, STATUS, SUM = range(0, 32, 4)
COPY, FILLING, IE, CLEAR = 1, 2, 4, 8
BUSY, DONE = 1, 2
ROW = 1 << 13               # two addresses this far apart are in different rows of one bank


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.cpu = AhbManager(dut.clk_i, dut.dreq_i, dut.drsp_o)
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
        self.mem = {}       # what each byte should be

    async def start(self):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
        dut.rx_busy_i.value = dut.tx_busy_i.value = dut.rx_we_i.value = dut.flush_i.value = 0
        await reset(dut, dut.clk_i, dut.rst_ni)
        cocotb.start_soon(self._ethernet_accesses())

    async def _ethernet_accesses(self):
        """The CPU uses the Ethernet buffers now and then."""
        while True:
            await FallingEdge(self.dut.clk_i)
            self.dut.rx_busy_i.value = random.random() < 0.1
            self.dut.tx_busy_i.value = random.random() < 0.1

    async def empty_cache(self):
        """Again and again, at any moment. Nobody may notice."""
        while True:
            for _ in range(random.randrange(1, 300)):
                await FallingEdge(self.dut.clk_i)
            self.dut.flush_i.value = 1
            while not int(self.dut.flushed_o.value):
                await FallingEdge(self.dut.clk_i)
            self.dut.flush_i.value = 0

    async def write(self, addr, data):
        """Whole words from the CPU."""
        words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]
        await self.cpu.run([(1, addr + 4 * i, 2, w) for i, w in enumerate(words)])
        self.mem.update({addr + i: b for i, b in enumerate(data)})

    async def check(self, start, end):
        """Everything from start to end must be as expected."""
        words = list(range(start & ~3, end, 4))
        results = await self.cpu.run([(0, a, 2, 0) for a in words])
        for addr, rsp in zip(words, results, strict=True):
            want = int.from_bytes([self.mem[addr + i] for i in range(4)], "little")
            assert rsp.data == want, f"{addr:#x}: {rsp.data:#x} instead of {want:#x}"

    async def go(self, dst, src, width, rows=1, strides=(0, 0), ctrl=COPY):
        await self.regs.write(SRC, src)
        await self.regs.write(DST, dst)
        await self.regs.write(SIZE, rows << 16 | width)
        await self.regs.write(STRIDE, (strides[1] & 0xFFFF) << 16 | strides[0] & 0xFFFF)
        await self.regs.write(CTRL, ctrl)

    async def wait(self):
        clocks = 0
        while True:
            status = await self.regs.read(STATUS)
            if not status & BUSY:
                break
            clocks += 3
        assert status == DONE
        await self.regs.write(STATUS, 0)
        assert await self.regs.read(STATUS) == 0
        return clocks

    async def fill_rx(self, data):
        for i in range(0, len(data), 4):
            await FallingEdge(self.dut.clk_i)
            self.dut.rx_we_i.value = 1
            self.dut.rx_waddr_i.value = i // 4
            self.dut.rx_wdata_i.value = int.from_bytes(data[i:i + 4], "little")
        await FallingEdge(self.dut.clk_i)
        self.dut.rx_we_i.value = 0

    async def read_tx(self, size):
        data = b""
        for i in range((size + 3) // 4):
            self.dut.tx_raddr_i.value = i
            await FallingEdge(self.dut.clk_i)
            data += int(self.dut.tx_rdata_o.value).to_bytes(4, "little")
        return data


def total(data, addr):
    """The sum that the hardware keeps, for bytes at this address."""
    return sum(b << 8 * (addr + i & 1) for i, b in enumerate(data))


@cocotb.test(timeout_time=40, timeout_unit="ms")
async def random_rectangles(dut):
    """Copies and fills of any shape, while the CPU reads the destination and writes elsewhere."""
    bench = Bench(dut)
    await bench.start()
    size = 3 * 1024
    emptying = None
    a, b, other = BASE + 0x100, BASE + ROW + 0x340, BASE + 2 * ROW
    for addr in (a, b, other):
        await bench.write(addr, random.randbytes(size))
    for i in range(60):
        if i == 40:
            emptying = cocotb.start_soon(bench.empty_cache())
        width = random.choice((random.randint(1, 9), random.randint(10, 80), random.randint(1000, 2600)))
        rows = random.randint(1, 6)
        strides = [width + random.randrange(40) for _ in range(2)]
        rows = min(rows, *((size - 1) // s for s in strides))
        if rows == 0:
            rows, strides = 1, [0, 0]
        spans = [(rows - 1) * s + width for s in strides]
        src, dst = a + random.randrange(size - spans[0] + 1), b + random.randrange(size - spans[1] + 1)
        ends = dst, dst + spans[1]
        if random.random() < 0.3:       # from the last row to the first
            src, dst = src + (rows - 1) * strides[0], dst + (rows - 1) * strides[1]
            strides = [-s for s in strides]
        fill = random.random() < 0.3
        await bench.check(b, b + size)  # so that the cache holds the old contents of some of it
        await bench.write(a + 4 * random.randrange(size // 4), random.randbytes(4))
        old = dict(bench.mem)
        pattern = random.randbytes(4)
        await bench.regs.write(FILL, int.from_bytes(pattern, "little"))
        await bench.go(dst, src, width, rows, strides, FILLING if fill else COPY)
        for y in range(rows):
            for x in range(width):
                to = dst + y * strides[1] + x
                bench.mem[to] = pattern[to & 3] if fill else old[src + y * strides[0] + x]
        while await bench.regs.read(STATUS) & BUSY:
            addrs = [random.randrange(ends[0], ends[1]) & ~3 for _ in range(6)]
            results = await bench.cpu.run([(0, addr, 2, 0) for addr in addrs])
            for addr, rsp in zip(addrs, results, strict=True):
                for i in range(4):
                    assert rsp.data >> 8 * i & 0xFF in (old[addr + i], bench.mem[addr + i])
            await bench.write(other + 4 * random.randrange(size // 4), random.randbytes(4))
        await bench.wait()
        await bench.check(b, b + size)
    emptying.cancel()
    await bench.check(a, a + size)
    await bench.check(other, other + size)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def overlapping_rows(dut):
    """Scrolling: up within one copy, and down with the rows in reverse."""
    bench = Bench(dut)
    await bench.start()
    pitch, rows, by = 1300, 5, 2
    area = pitch * (rows + by)
    for down in (False, True):
        data = random.randbytes(area)
        await bench.write(BASE, data)
        top, low = BASE, BASE + by * pitch
        src, dst = (top, low) if down else (low, top)
        last = (rows - 1) * pitch if down else 0
        await bench.go(dst + last, src + last, pitch, rows, [-pitch if down else pitch] * 2)
        for i in range(rows * pitch):
            bench.mem[dst + i] = data[src - BASE + i]
        await bench.wait()
        await bench.check(BASE, BASE + area)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def whole_memory(dut):
    """Between places all over the SDRAM, including its first and last byte."""
    bench = Bench(dut)
    await bench.start()
    size, rows = 300, 2
    last = BASE + (1 << 25) - 2 * 1024
    places = [BASE, last, *(BASE + 4096 * p for p in random.sample(range(1, 8191), 6)), BASE, last]
    for start in set(places):
        await bench.write(start, random.randbytes(2048))
    for src, dst in zip(places, places[1:], strict=False):
        at, strides = random.randrange(700), [1024, 2048 - size]       # the last row ends with the last byte
        await bench.go(dst, src + at, size, rows, strides)
        for y in range(rows):
            row = [bench.mem[src + at + y * strides[0] + x] for x in range(size)]
            bench.mem.update({dst + y * strides[1] + x: b for x, b in enumerate(row)})
        await bench.wait()
        await bench.check(dst, dst + 2048)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def largest_sizes(dut):
    """The longest row, and many rows."""
    bench = Bench(dut)
    await bench.start()
    await bench.regs.write(FILL, 0x44332211)
    for width, rows, stride in ((0xFFFF, 1, 0), (1, 300, 8)):
        start = BASE + 0x1_0001
        end = start + width if rows == 1 else start + (rows - 1) * stride + width
        await bench.write(start - 1, bytes(4))
        await bench.write((end & ~3) - 4, bytes(12))
        before = dict(bench.mem)
        await bench.go(start, 0, width, rows, (0, stride), FILLING)
        await bench.wait()
        for addr in (start, start + (rows - 1) * stride // 2 // 8 * 8 + width // 2, end - 1):
            rsp, = await bench.cpu.run([(0, addr & ~3, 2, 0)])
            assert rsp.data >> 8 * (addr & 3) & 0xFF == 0x11 * ((addr & 3) + 1), f"{addr:#x}"
        for addr in (start - 1, end):
            rsp, = await bench.cpu.run([(0, addr & ~3, 2, 0)])
            assert rsp.data >> 8 * (addr & 3) & 0xFF == before[addr], f"{addr:#x}"


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def sum_wraps(dut):
    """The sum goes on over several copies, and has 32 bits."""
    bench = Bench(dut)
    await bench.start()
    await bench.fill_rx(b"\xff" * 4096)
    want = 0
    for i in range(34):
        await bench.go(BASE, RX, 4096, ctrl=COPY | (CLEAR if i == 0 else 0))
        await bench.wait()
        want = (want + 2048 * 0xFFFF) % (1 << 32)
        assert await bench.regs.read(SUM) == want
    assert want < 1 << 31


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def received_frames(dut):
    """From the receive buffers to any address, with the sum."""
    bench = Bench(dut)
    await bench.start()
    rx = random.randbytes(4096)
    await bench.fill_rx(rx)
    await bench.write(BASE, random.randbytes(4096))
    for i in range(40):
        size = random.choice((random.randint(1, 20), random.randint(60, 1514)))
        offset = random.choice((2, 0x802)) if i % 2 else random.randrange(4096 - size)
        dst = BASE + 64 + random.randrange(1500)
        await bench.go(dst, RX + offset, size, ctrl=COPY | CLEAR)
        bench.mem.update({dst + j: b for j, b in enumerate(rx[offset:offset + size])})
        await bench.wait()
        assert await bench.regs.read(SUM) == total(rx[offset:offset + size], offset)
        await bench.check(BASE, BASE + 4096)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def sent_frames(dut):
    """To the transmit buffer from fragments that begin and end anywhere, with the sum of them all."""
    bench = Bench(dut)
    await bench.start()
    await bench.write(BASE, random.randbytes(4096))
    for _ in range(40):
        frame, ctrl = b"", COPY | CLEAR
        start = random.choice((2, random.randrange(8)))
        while len(frame) < 1000 and (not frame or random.random() < 0.7):
            size = random.choice((random.randint(1, 8), random.randint(9, 500)))
            src = BASE + random.randrange(4096 - size)
            await bench.go(TX + start + len(frame), src, size, ctrl=ctrl)
            await bench.wait()
            frame += bytes(bench.mem[src + i] for i in range(size))
            ctrl = COPY
        assert (await bench.read_tx(start + len(frame)))[start:start + len(frame)] == frame
        assert await bench.regs.read(SUM) == total(frame, start)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def waits_for_the_cpu(dut):
    """A copy that starts straight after stores gets the new data."""
    bench = Bench(dut)
    await bench.start()
    places = [BASE + i * ROW for i in range(6)]
    for addr in [*places, BASE + 0x1000]:
        await bench.write(addr, bytes(4))
    for _ in range(20):
        await bench.regs.write(SRC, places[-1])
        await bench.regs.write(DST, BASE + 0x1000)
        await bench.regs.write(SIZE, 1 << 16 | 4)
        data = [random.randbytes(4) for _ in places]
        await bench.cpu.run([(1, a, 2, int.from_bytes(d, "little")) for a, d in zip(places, data, strict=True)])
        assert not int(dut.cpu_idle_o.value)
        await bench.regs.write(CTRL, COPY)
        await bench.wait()
        bench.mem.update({BASE + 0x1000 + i: b for i, b in enumerate(data[-1])})
        await bench.check(BASE + 0x1000, BASE + 0x1004)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def control(dut):
    """The interrupt, sizes of 0, and writes to the registers during a copy."""
    bench = Bench(dut)
    await bench.start()
    await bench.write(BASE, random.randbytes(2048))
    for size in (0, 5, 0xFFFF, 1 << 16, 0xFFFF << 16):
        await bench.regs.write(DST, BASE)
        await bench.regs.write(SIZE, size)
        await bench.regs.write(CTRL, FILLING | IE)
        assert int(dut.irq_o.value) and await bench.regs.read(STATUS) == DONE
        await bench.regs.write(STATUS, 0)
        assert not int(dut.irq_o.value)
    await bench.go(BASE + 1024, BASE, 1000, ctrl=COPY | IE)
    for reg in (SRC, DST, SIZE, STRIDE, CTRL):
        await bench.regs.write(reg, 0xFFFF_FFF3)
        assert await bench.regs.read(STATUS) == BUSY and not int(dut.irq_o.value)
    while not int(dut.irq_o.value):
        await FallingEdge(dut.clk_i)
    bench.mem.update({BASE + 1024 + i: bench.mem[BASE + i] for i in range(1000)})
    await bench.wait()
    await bench.check(BASE, BASE + 2048)


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def speed(dut):
    """Close to what the memory can do, even with the frequent refreshes of this testbench."""
    bench = Bench(dut)
    await bench.start()
    await bench.write(BASE, bytes(4096))
    for name, ctrl, limit in (("copy", COPY, 1500), ("fill", FILLING, 800)):
        await bench.go(BASE + ROW, BASE + 3, 4000, ctrl=ctrl)
        clocks = await bench.wait()
        dut._log.info(f"{name} of 4000 bytes: {clocks} clocks")
        assert clocks < limit


@cocotb.test()
async def register_map(dut):
    dut.dreq_i.value = dut.rx_busy_i.value = dut.rx_we_i.value = dut.tx_busy_i.value = dut.flush_i.value = 0
    await check_registers(dut, "dma")
