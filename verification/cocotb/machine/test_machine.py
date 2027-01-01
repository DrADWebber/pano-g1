# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The Atari Lynx as software uses it: load, start, play, pause, look into it, and stop."""

import pathlib
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, ValueChange
from common.bus import ApbManager, reset
from common.regcheck import check_registers

CTRL, MEMORY, PICTURE, INPUT, CART, STATUS, TIME, ACCESS = range(0, 32, 4)
RUN, HOLD, FAST = 1, 2, 4
STOPPED, LATE = 1, 2
DISP_CTRL, DISP_MODE = 0x0, 0xC
FOUR_TIMES, RGB, FOLLOW, BORDER = 2, 4, 8, 36 << 8
SCREENS, WIDTH, HEIGHT = (0x2000, 0x4000), 160, 102
FOLDER = pathlib.Path(cocotb.plusargs["dir"])

# lda #0; sta $11
# loop: lda $FCB0; sta $10    the joystick
#       lda $FCB2; ldx $11; sta $0400,x    a byte of the cartridge
#       inc $11; bne loop
# wait: lda $FCB0; sta $10; inc $12
#       lda $FD0A; cmp #50; bne wait       once in each picture, in line 50:
#       lda $13; eor $14; sta $13; sta $FD95    the next one comes from the other address, if $14 is not 0
# same: lda $FD0A; cmp #50; beq same; bra wait
PROGRAM = bytes.fromhex("A9008511 ADB0FC8510 ADB2FCA6119D0004 E611D0EF"
                        "ADB0FC8510E612 AD0AFDC932D0F2 A513451485138D95FD AD0AFDC932F0F9 80E0")


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
        self.disp = ApbManager(dut.clk_i, dut.disp_apb_i, dut.disp_apb_o)

    async def load(self):
        """A program, its picture and a cartridge, as the host's CPU would put them into the SDRAM."""
        memory = bytearray(2 << 20)
        memory[0x0200:0x0200 + len(PROGRAM)] = PROGRAM
        memory[0x1FFFC:0x1FFFE] = b"\x00\x02"
        memory[0x13] = SCREENS[0] >> 8
        self.screens = [random.randbytes(WIDTH * HEIGHT // 2) for _ in SCREENS]
        for address, data in zip(SCREENS, self.screens, strict=True):
            memory[address:address + len(data)] = data
        self.cart = random.randbytes(1024)
        memory[0x100000:0x100000 + len(self.cart)] = self.cart
        with (FOLDER / "memory.hex").open("w") as f:
            f.write("\n".join(f"{w:08x}" for w in memoryview(memory).cast("I")) + "\n")
        self.dut.load_i.value = 1
        await FallingEdge(self.dut.clk_i)
        self.dut.load_i.value = 0

    async def start(self):
        dut = self.dut
        dut.load_i.value = dut.dump_i.value = 0
        cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
        await reset(dut, dut.clk_i, dut.rst_ni)
        await self.load()
        await self.regs.write(MEMORY, 0)
        await self.regs.write(PICTURE, 0x200000)
        await self.regs.write(CART, 0x09)               # bank 0 with pages of 512 bytes, no bank 1
        # Held at its first cycle, so that the host can set registers as the original's boot ROM does
        await self.regs.write(CTRL, RUN | HOLD)
        self.colours = [random.getrandbits(12) for _ in range(16)]
        for i, colour in enumerate(self.colours):
            await self.poke(0xFDA0 + i, colour >> 4 & 15)
            await self.poke(0xFDB0 + i, (colour & 15) << 4 | colour >> 8)
        for address, value in ((0xFD00, 158), (0xFD01, 0x18), (0xFD08, 104), (0xFD09, 0x1F), (0xFD93, 0x29),
                               (0xFD94, SCREENS[0] & 0xFF), (0xFD95, SCREENS[0] >> 8), (0xFD92, 0x09)):
            await self.poke(address, value)
        assert await self.regs.read(TIME) == 0
        await self.disp.write(DISP_MODE, BORDER | FOLLOW | RGB | FOUR_TIMES)
        await self.disp.write(DISP_CTRL, 1)

    async def access(self, word):
        await self.regs.write(ACCESS, word)
        for _ in range(100):
            got = await self.regs.read(ACCESS)
            if not got >> 31:
                return got >> 16 & 0xFF
        raise AssertionError("the access never ends")

    async def poke(self, address, value):
        await self.access(1 << 24 | value << 16 | address)

    async def peek(self, address):
        return await self.access(address)

    async def stopped(self):
        for _ in range(3000):
            if await self.regs.read(STATUS) & STOPPED:
                return
        raise AssertionError("it does not stop")

    async def dump(self):
        await self.stopped()
        self.dut.dump_i.value = 1
        await FallingEdge(self.dut.clk_i)
        self.dut.dump_i.value = 0
        await FallingEdge(self.dut.clk_i)
        words = [int(w, 16) for w in (FOLDER / "dump.hex").read_text().split() if w[0] not in "@/"]
        return b"".join(w.to_bytes(4, "little") for w in words)

    async def frame(self):
        await ValueChange(self.dut.frames_o)
        await FallingEdge(self.dut.clk_i)
        return (FOLDER / "frame.raw").read_bytes()

    async def pictures(self, count):
        """Waits for so many more pictures of the machine."""
        first = await self.regs.read(STATUS) >> 16
        while (await self.regs.read(STATUS) >> 16) - first & 0xFFFF < count:
            await ClockCycles(self.dut.clk_i, 5000)

    def shown(self, which=0):
        want = bytearray(3 * 640 * 36)
        colours = [bytes(17 * (c >> shift & 15) for shift in (8, 4, 0)) * 4 for c in self.colours]
        for y in range(HEIGHT):
            line = self.screens[which][y * WIDTH // 2:][:WIDTH // 2]
            want += b"".join(colours[b >> 4] + colours[b & 15] for b in line) * 4
        return bytes(want + bytes(3 * 640 * 36))


def same(got, want):
    if got != want:
        assert len(got) == len(want)
        first = next(i for i in range(len(want)) if got[i] != want[i])
        raise AssertionError(f"differs from pixel {first // 3 % 640}, {first // 3 // 640}")


@cocotb.test(timeout_time=400, timeout_unit="ms")
async def play(dut):
    """From loading to stopping, with the picture at the pins of the DAC."""
    bench = Bench(dut)
    await bench.start()
    await bench.regs.write(INPUT, 0x41)
    await bench.regs.write(CTRL, RUN)
    await bench.pictures(2)
    await bench.frame()
    await bench.frame()
    same(await bench.frame(), bench.shown())

    # Two pictures in turn. Each frame of the monitor has the machine's last complete one.
    await bench.regs.write(CTRL, RUN | HOLD)
    await bench.stopped()
    await bench.poke(0x14, SCREENS[0] >> 8 ^ SCREENS[1] >> 8)
    await bench.regs.write(CTRL, RUN)
    await bench.pictures(2)
    await bench.frame()
    await bench.frame()
    got = await bench.frame()
    first = int(dut.shown_o.value) + (got == bench.shown(1))
    for _ in range(5):
        got = await bench.frame()
        same(got, bench.shown(int(dut.shown_o.value) - first & 1))

    # Its time runs at 16 MHz, within the 10 ms that it may be behind.
    before = await bench.regs.read(TIME)
    await ClockCycles(dut.clk_i, 1_000_000)
    ticks = await bench.regs.read(TIME) - before
    assert abs(ticks - 640_000) < 1000, f"{ticks} ticks in 40 ms"
    assert not await bench.regs.read(STATUS) & LATE

    # Hold: time stands still, the memory has everything, and the host can look and change things.
    await bench.regs.write(CTRL, RUN | HOLD)
    memory = await bench.dump()
    now = await bench.regs.read(TIME)
    assert memory[0x10] == 0x41
    assert memory[0x400:0x500] == bench.cart[:256]
    assert await bench.peek(0x12) == memory[0x12]
    assert await bench.peek(0xFFFD) == 0x02
    await bench.poke(0x10, 0x99)
    assert (await bench.dump())[0x10] == 0x99
    assert await bench.frame() in (bench.shown(0), bench.shown(1))
    assert await bench.regs.read(TIME) == now

    # And on
    await bench.regs.write(INPUT, 0x82)
    await bench.regs.write(CTRL, RUN)
    await ClockCycles(dut.clk_i, 20_000)
    await bench.regs.write(CTRL, RUN | HOLD)
    after = await bench.dump()
    assert after[0x10] == 0x82
    assert after[0x12] != memory[0x12]
    assert await bench.regs.read(TIME) > now

    # Stop, load something else and start again. Nothing old may be left in the cache.
    await bench.regs.write(CTRL, 0)
    await bench.stopped()
    await ClockCycles(dut.clk_i, 4)
    assert await bench.regs.read(TIME) == 0
    await bench.load()
    await bench.regs.write(CTRL, RUN | FAST)
    await ClockCycles(dut.clk_i, 100_000)
    ticks = await bench.regs.read(TIME)
    assert ticks > 66_000, f"{ticks} ticks in 100000 clocks is not fast"
    await bench.regs.write(CTRL, 0)
    memory = await bench.dump()
    assert memory[0x10] == 0x82
    assert memory[0x400:0x500] == bench.cart[:256]


@cocotb.test()
async def register_map(dut):
    dut.load_i.value = dut.dump_i.value = 0
    ApbManager(dut.clk_i, dut.disp_apb_i, dut.disp_apb_o)
    await check_registers(dut, "machine")
