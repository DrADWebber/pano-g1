# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The sound block: every sample at the codec's pins, a machine that stops and hurries, and the codec's registers."""

import math
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, Timer
from common.bus import ApbManager, reset
from common.regcheck import check_registers

CTRL, STATUS, DATA, I2C = 0x0, 0x4, 0x8, 0xC
PLAY, MACHINE, IE = 1, 2, 4
EMPTY = 1 << 16
RATE = 25e6 / 512
# gain and cost of the machines in apb_machine: Lynx, C64, NES, Master System, ZX Spectrum
SPEEDS = ((16, 25), (179, 4542), (63, 880), (63, 440), (62, 437), (63, 450))


def filtered(samples):
    """What the block's filter makes of one channel."""
    mean, out = 0, []
    for now in samples:
        diff = now - (mean >> 10)
        mean += diff
        out.append(max(-32768, min(32767, diff)))
    return out


class Bench:
    def __init__(self, dut):
        self.dut = dut
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
        self.heard = []
        dut.gain_i.value, dut.cost_i.value = 63, 450
        dut.tone_i.value = 1000
        dut.stall_i.value = 0

    async def start(self):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
        await reset(dut, dut.clk_i, dut.rst_ni)
        cocotb.start_soon(self._listen())

    async def _listen(self):
        while True:
            await RisingEdge(self.dut.valid_o)
            await Timer(1, "ns")
            self.heard.append((self.dut.left_o.value.to_signed(), self.dut.right_o.value.to_signed()))
            if len(self.heard) > 1:
                assert int(self.dut.frame_o.value) == 256

    async def level(self):
        return await self.regs.read(STATUS) & 0x3FF

    async def hears(self, count):
        while len(self.heard) < count:
            await RisingEdge(self.dut.valid_o)
            await Timer(2, "ns")


@cocotb.test()
async def registers(dut):
    bench = Bench(dut)
    del bench
    await check_registers(dut, "audio")


@cocotb.test()
async def plays_samples(dut):
    """Random samples, written when the interrupt asks for them. Then the buffer runs empty, and is started again."""
    bench = Bench(dut)
    await bench.start()
    for _ in range(2):
        # Loud and quiet, with offsets. The first one is not 0, so that its place in the output is known.
        size = random.choice((20, 2000, 32767))
        samples = [(random.randint(-size, size), random.randint(-size, size)) for _ in range(900)]
        samples[0] = (1000, -1000)
        # The filter's average follows the loudest values, so the opposite ones do not fit into 16 bits.
        samples[300:420] = [(-32768, 32767)] * 100 + [(32767, -32768)] * 20
        bench.heard.clear()
        await bench.regs.write(CTRL, PLAY | IE)
        assert not await bench.regs.read(STATUS) & EMPTY
        left = list(samples)
        while left:
            while not int(dut.irq_o.value):
                await ClockCycles(dut.clk_i, 100)
            assert await bench.level() <= 256
            for sample in left[:256]:
                await bench.regs.write(DATA, sample[1] % 65536 << 16 | sample[0] % 65536)
            left = left[256:]
            assert not await bench.regs.read(STATUS) & EMPTY
        while await bench.level():
            await ClockCycles(dut.clk_i, 500)
        await bench.hears(len(bench.heard) + 20)
        assert await bench.regs.read(STATUS) & EMPTY
        first = next(i for i, s in enumerate(bench.heard) if s != (0, 0))
        got = bench.heard[first:]
        # The last one stays when there are no more.
        samples += [samples[-1]] * (len(got) - len(samples))
        want = list(zip(filtered([s[0] for s in samples]), filtered([s[1] for s in samples]), strict=True))
        for i, (g, w) in enumerate(zip(got, want, strict=True)):
            assert g == w, f"sample {i} is {g}, not {w}"
        await bench.regs.write(STATUS, 0)
        assert await bench.regs.read(STATUS) & EMPTY        # only a 1 clears it
        # Off: the rest fades, because the filter's average is still there.
        await bench.regs.write(CTRL, 0)
        await bench.regs.write(STATUS, EMPTY)
        assert await bench.regs.read(STATUS) == 0
        dut.rst_ni.value = 0
        await ClockCycles(dut.clk_i, 5)
        dut.rst_ni.value = 1
        await ClockCycles(dut.clk_i, 5)


@cocotb.test()
async def full_buffer(dut):
    """Samples without room are lost, and the ones before them are not."""
    bench = Bench(dut)
    await bench.start()
    await bench.regs.write(CTRL, PLAY)
    for i in range(530):
        await bench.regs.write(DATA, 0x10001 * (i + 1))
    level = await bench.level()
    assert 505 <= level <= 512, level
    assert not int(dut.irq_o.value)
    # Another source starts with an empty buffer.
    await bench.regs.write(CTRL, PLAY | MACHINE)
    assert await bench.level() < 5


def fit(heard, tone):
    """The amplitude of the tone, and how much else there is."""
    n = len(heard)
    step = 2 * math.pi * tone / RATE
    a = sum(v * math.sin(step * i) for i, v in enumerate(heard)) * 2 / n
    b = sum(v * math.cos(step * i) for i, v in enumerate(heard)) * 2 / n
    rest = [v - a * math.sin(step * i) - b * math.cos(step * i) for i, v in enumerate(heard)]
    return math.hypot(a, b), math.sqrt(sum(v * v for v in rest) / n)


@cocotb.test()
async def machine_with_stops(dut):
    """A tone from a machine that stops for up to 3 ms. It must arrive as if the machine had never stopped."""
    bench = Bench(dut)
    gain, cost = random.choice(SPEEDS)
    # A whole number of waves in 600 samples
    count, waves = 600, random.randint(5, 60)
    tone = waves * RATE / count
    dut.gain_i.value, dut.cost_i.value = gain, cost
    dut.tone_i.value = round(tone)
    dut.stall_i.value = 75_000
    await bench.start()
    await bench.regs.write(CTRL, PLAY | MACHINE)
    # The filter's average needs some time to find the offset.
    await bench.hears(256 + 4500)
    assert not await bench.regs.read(STATUS) & EMPTY
    assert 60 < await bench.level() < 450
    await bench.hears(len(bench.heard) + count)
    for channel, size in ((0, 12000), (1, 3000)):
        got = [s[channel] for s in bench.heard[-count:]]
        mean = sum(got) / count
        loud, rest = fit([v - mean for v in got], round(tone))
        dut._log.info("speed %d/%d, %d Hz: amplitude %.0f of %d, and %.0f of something else, mean %.0f",
                      gain, cost, round(tone), loud, size, rest, mean)
        assert abs(loud / size - 1) < 0.05
        # Two clocks of a slow machine are a large part of a sample.
        assert rest < size * 0.02
        assert abs(mean) < size * 0.1


async def send(bench, address, number, value):
    """Writes a register of the codec. Returns whether it answered each byte."""
    async def lines(scl, sda):
        await bench.regs.write(I2C, scl | sda << 1)
        await Timer(1500, "ns")

    answers = []
    await lines(1, 1)
    await lines(1, 0)
    for byte in (address << 1, number << 1 | value >> 8, value & 255):
        await lines(0, 0)
        for i in range(7, -1, -1):
            await lines(0, byte >> i & 1)
            await lines(1, byte >> i & 1)
            await lines(0, byte >> i & 1)
        await lines(0, 1)
        await lines(1, 1)
        answers.append(not await bench.regs.read(I2C) >> 9 & 1)
        await lines(0, 1)
    await lines(0, 0)
    await lines(1, 0)
    await lines(1, 1)
    return answers


@cocotb.test()
async def codec_registers(dut):
    bench = Bench(dut)
    await bench.start()
    assert await bench.regs.read(I2C) == 0x303
    assert await send(bench, 0x1A, 25, 0x0C0) == [True] * 3
    assert await send(bench, 0x1B, 25, 0x0C0) == [False] * 3
    assert int(dut.writes_o.value) == 1
    assert not int(dut.on_o.value)
    for number, value in ((26, 0x1F8), (7, 0x002), (34, 0x150), (37, 0x150), (24, 0x010), (5, 0)):
        assert await send(bench, 0x1A, number, value) == [True] * 3
    assert int(dut.on_o.value)
