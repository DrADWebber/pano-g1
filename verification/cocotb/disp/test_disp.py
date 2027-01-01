# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The display: every pixel of whole frames, changes between frames, and a memory that is too slow."""

import pathlib
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, ValueChange
from common.bus import ApbManager, reset
from common.regcheck import check_registers

BASE = 0x8000_0000
CTRL, PICTURE, STATUS, MODE, PALETTE = 0x0, 0x4, 0x8, 0xC, 0x400
RGB, FOLLOW = 4, 8
ON, IE = 1, 2
ENDED, LATE = 1, 2
SIZE = 640 * 480
FOLDER = pathlib.Path(cocotb.plusargs["dir"])


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)

    async def start(self, busy):
        dut = self.dut
        dut.load_i.value = dut.stall_i.value = dut.picture_i.value = 0
        dut.busy_i.value = busy
        cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
        await reset(dut, dut.clk_i, dut.rst_ni)
        # Two pictures, near the start and the end of the memory. Bits 24:7 of their addresses are opposites.
        place = (1 << 25) - SIZE - 128 * random.randrange(100)
        self.at = [(1 << 25) - 128 - place, place]
        self.pictures = [random.randbytes(SIZE), random.randbytes(SIZE)]
        with (FOLDER / "picture.hex").open("w") as f:
            for at, data in zip(self.at, self.pictures, strict=True):
                f.write(f"@{at // 4:x}\n")
                f.write("\n".join(f"{w:08x}" for w in memoryview(data).cast("I")) + "\n")
        dut.load_i.value = 1
        await FallingEdge(dut.clk_i)
        dut.load_i.value = 0
        self.colours = [random.randbytes(3) for _ in range(256)]
        for i, colour in enumerate(self.colours):
            # Bits 31:24 have no meaning.
            await self.regs.write(PALETTE + 4 * i, random.randrange(256) << 24 | int.from_bytes(colour, "big"))

    async def frame(self):
        """The frame that ends next, as it is at the pins."""
        await ValueChange(self.dut.frames_o)
        await FallingEdge(self.dut.clk_i)
        assert int(self.dut.visible_o.value) == SIZE
        return (FOLDER / "frame.raw").read_bytes()

    def shown(self, which):
        table = b"".join(self.colours)
        planes = [self.pictures[which].translate(table[i::3]) for i in range(3)]
        want = bytearray(3 * SIZE)
        for i, plane in enumerate(planes):
            want[i::3] = plane
        return bytes(want)

    def enlarged(self, which, scale, rgb, border):
        data, times = self.pictures[which], 1 << scale
        want = bytearray(3 * 640 * border)
        for y in range((480 - 2 * border) // times):
            line = data[1024 * y:][: (640 // times) << rgb]
            if rgb:
                pixels = [bytes(17 * c for c in (hi & 15, lo >> 4, lo & 15))
                          for lo, hi in zip(line[::2], line[1::2], strict=True)]
            else:
                pixels = [self.colours[i] for i in line]
            want += b"".join(p * times for p in pixels) * times
        return bytes(want + bytes(3 * 640 * border))

    async def clear(self):
        await self.regs.write(STATUS, ENDED | LATE)


def same(got, want):
    if got != want:
        first = next(i for i in range(len(want)) if got[i] != want[i])
        raise AssertionError(f"differs from pixel {first // 3 % 640}, {first // 3 // 640}")


@cocotb.test(timeout_time=200, timeout_unit="ms")
async def pictures(dut):
    """On, a new picture halfway through a frame, and off, while the memory is as busy as it can be."""
    bench = Bench(dut)
    await bench.start(busy=1)
    await bench.regs.write(PICTURE, BASE + bench.at[0])
    await bench.regs.write(CTRL, ON)
    assert await bench.frame() == bytes(3 * SIZE)       # it starts with the next one
    await ClockCycles(dut.clk_i, random.randrange(300_000))
    await bench.regs.write(PICTURE, BASE + bench.at[1])
    same(await bench.frame(), bench.shown(0))
    await bench.regs.write(CTRL, 0)
    same(await bench.frame(), bench.shown(1))
    assert not int(dut.active_o.value)
    assert not await bench.regs.read(STATUS) & LATE


@cocotb.test(timeout_time=300, timeout_unit="ms")
async def modes(dut):
    """Enlarged pictures, 16-bit colours, black lines, and the address from the other hardware."""
    bench = Bench(dut)
    await bench.start(busy=1)
    await bench.regs.write(CTRL, ON)
    modes = [(1, 0), (1, 1), (2, 1), (0, 0)]        # those with 320 or 640 bytes for each line
    random.shuffle(modes)
    before = None
    odd = random.sample([43, 213], 2)               # only pictures of half the size allow these
    for i, (scale, rgb) in enumerate([*modes, modes[0]]):
        follow = random.randrange(2)
        which = i % 2 if follow else 1 - i % 2
        border = random.choice([0, 36, 40, random.randrange(59) * 4]) if scale or rgb else 0
        if scale == 1 and odd:
            border = odd.pop()
        # The address that is not in use is that of the other picture.
        dut.picture_i.value = bench.at[which if follow else 1 - which] >> 7
        await bench.regs.write(PICTURE, BASE + bench.at[1 - which if follow else which])
        await bench.regs.write(MODE, border << 8 | follow * FOLLOW | rgb * RGB | scale)
        got = await bench.frame()
        if before:
            same(got, before)
        before = bench.enlarged(which, scale, rgb, border) if scale or rgb else bench.shown(which)
    same(await bench.frame(), before)
    assert not await bench.regs.read(STATUS) & LATE


@cocotb.test(timeout_time=200, timeout_unit="ms")
async def slow_memory(dut):
    """LATE is set, and the next frame is good again."""
    bench = Bench(dut)
    await bench.start(busy=0)
    await bench.regs.write(PICTURE, BASE + bench.at[0])
    await bench.regs.write(CTRL, ON)
    await bench.frame()
    await bench.clear()
    await ClockCycles(dut.clk_i, 100_000)          # into the picture
    assert await bench.regs.read(STATUS) & 3 == 0
    dut.stall_i.value = 1
    await ClockCycles(dut.clk_i, 10_000)
    dut.stall_i.value = 0
    assert await bench.regs.read(STATUS) & 3 == LATE
    assert await bench.frame() != bench.shown(0)
    # Each flag goes with its own bit, and only with a 1.
    for value, left in ((0, ENDED | LATE), (ENDED, LATE), (0, LATE), (LATE, 0)):
        await bench.regs.write(STATUS, value)
        assert await bench.regs.read(STATUS) & 3 == left
    same(await bench.frame(), bench.shown(0))
    assert not await bench.regs.read(STATUS) & LATE


@cocotb.test(timeout_time=200, timeout_unit="ms")
async def late_at_the_end(dut):
    """A frame that is behind, with data still arriving when it ends. The next one must not get any of it."""
    bench = Bench(dut)
    await bench.start(busy=0)
    await bench.regs.write(PICTURE, BASE + bench.at[0])
    await bench.regs.write(CTRL, ON)
    await bench.frame()
    # That was line 490 of 525. The next frame's data ends with line 480.
    await ClockCycles(dut.clk_i, 100_000)
    dut.stall_i.value = 1
    await ClockCycles(dut.clk_i, 10_000)
    dut.stall_i.value = 0
    end = (525 - 490 + 480) * 800 - 110_000
    late = random.randrange(20, 150)        # filling the buffer again takes about 300
    await ClockCycles(dut.clk_i, end - 3000)
    dut.stall_i.value = 1
    await ClockCycles(dut.clk_i, 3000 - late)
    dut.stall_i.value = 0
    await bench.frame()
    same(await bench.frame(), bench.shown(0))


@cocotb.test(timeout_time=100, timeout_unit="ms")
async def interrupt(dut):
    """Once a frame, 800 x 525 clocks apart."""
    bench = Bench(dut)
    await bench.start(busy=0)
    await bench.clear()
    await bench.regs.write(CTRL, IE)
    times = []
    # The counter starts just before a carry, and before its end.
    for count in (0x7FFF, 0xFFFF):
        dut.u_disp.frames_q.value = count
        assert await bench.regs.read(STATUS) >> 16 == count
        assert not int(dut.irq_o.value)
        await RisingEdge(dut.irq_o)
        times.append(cocotb.simtime.get_sim_time("step"))
        status = await bench.regs.read(STATUS)
        assert status & 3 == ENDED and status >> 16 == (count + 1) % 65536
        await bench.clear()
    assert times[1] - times[0] == cocotb.utils.get_sim_steps(800 * 525 * 40, "ns")
    await bench.regs.write(CTRL, 0)
    await RisingEdge(dut.vsync_no)
    assert not int(dut.irq_o.value)


@cocotb.test()
async def register_map(dut):
    dut.load_i.value = dut.stall_i.value = dut.busy_i.value = dut.picture_i.value = 0
    await check_registers(dut, "disp")
