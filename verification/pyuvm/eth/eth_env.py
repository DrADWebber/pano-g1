# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""pyuvm environment for the Ethernet MAC: three APB agents, an MII agent, a scoreboard and coverage.

The monitors only watch the pins. The scoreboard works out from the frames on the wire which ones the
MAC must deliver, count as damaged, count as lost, or ignore. It then compares that with what software
reads from the buffers and counters.
"""

import collections
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time
from common import eth_mac as m
from common.apb_uvm import ApbAgent, RegisterSequence
from common.bus import reset
from common.ethernet import MiiSink, MiiSource, fcs
from pyuvm import (
    ConfigDB,
    uvm_agent,
    uvm_analysis_port,
    uvm_component,
    uvm_driver,
    uvm_env,
    uvm_sequence,
    uvm_sequence_item,
    uvm_sequencer,
    uvm_test,
    uvm_tlm_analysis_fifo,
)

BROADCAST = b"\xff" * 6
MIN_FRAME, MAX_FRAME, FCS = 60, 1514, 4


async def reset_done():
    """Registers hold random values before reset, so the pins could look like a frame."""
    await FallingEdge(cocotb.top.rst_ni)
    await RisingEdge(cocotb.top.rst_ni)


class EthConfig:
    def randomize(self, index):
        self.mac = bytes([random.getrandbits(8) & 0xFE]) + random.randbytes(5)
        self.promiscuous = index % 3 == 2
        self.fast = index % 5 != 4                  # 100 Mbit/s, otherwise 10 Mbit/s
        clock = 40_000 if self.fast else 400_000
        # The standard allows 100 parts per million. Use more, so that the clocks drift through
        # every alignment.
        self.rx_ps = 2 * round(clock * random.uniform(0.499, 0.501))
        self.tx_ps = 2 * round(clock * random.uniform(0.499, 0.501))
        self.reader_delay = random.choice((0, 0, 200, 3000))


class FrameItem(uvm_sequence_item):
    def __init__(self, name, frame, gap, **damage):
        super().__init__(name)
        self.frame, self.gap, self.damage = frame, gap, damage


class MiiDriver(uvm_driver):
    async def run_phase(self):
        source = MiiSource(cocotb.top.clk_rx_i, cocotb.top.mii_rx_i)
        while True:
            item = await self.seq_item_port.get_next_item()
            await source.send(item.frame, gap=item.gap, **item.damage)
            self.seq_item_port.item_done()


class Start(uvm_sequence_item):
    """A start-of-frame marker was received."""


class Finish(uvm_sequence_item):
    def __init__(self, name, nibbles, error):
        super().__init__(name)
        self.error = error
        self.stray = len(nibbles) % 2 == 1
        self.data = bytes(a | b << 4 for a, b in zip(nibbles[::2], nibbles[1::2], strict=False))
        self.crc_ok = len(self.data) >= FCS and fcs(self.data[:-FCS]) == self.data[-FCS:]

    @property
    def good(self):
        size = len(self.data) - FCS
        return self.crc_ok and not self.error and MIN_FRAME <= size <= MAX_FRAME


class MiiRxMonitor(uvm_component):
    """Publishes a Start and then a Finish for each frame towards the MAC."""

    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)

    async def run_phase(self):
        clk, pins = cocotb.top.clk_rx_i, cocotb.top.mii_rx_i
        await reset_done()
        while True:
            while not int(pins.value) & 0x20:
                await pins.value_change
            preamble, nibbles, error = [], None, False
            while True:
                await RisingEdge(clk)
                value = int(pins.value)
                if not value & 0x20:
                    break
                if nibbles is not None:
                    nibbles.append(value & 0xF)
                    error |= bool(value & 0x10)
                else:
                    preamble.append(value & 0xF)
                    if set(preamble[:-1]) == {5} and preamble[-1] == 0xD:
                        nibbles = []
                        self.ap.write(Start("start"))
            if nibbles is not None:
                self.ap.write(Finish("finish", nibbles, error))


class MiiTxMonitor(uvm_component):
    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)

    async def run_phase(self):
        await reset_done()
        sink = MiiSink(cocotb.top.clk_tx_i, cocotb.top.mii_tx_o)
        cocotb.start_soon(sink.run())
        while True:
            self.ap.write(await sink.frames.get())


class MiiAgent(uvm_agent):
    def build_phase(self):
        self.sequencer = uvm_sequencer("sequencer", self)
        self.driver = MiiDriver("driver", self)
        self.rx_monitor = MiiRxMonitor("rx_monitor", self)
        self.tx_monitor = MiiTxMonitor("tx_monitor", self)

    def connect_phase(self):
        self.driver.seq_item_port.connect(self.sequencer.seq_item_export)


class Scoreboard(uvm_component):
    """Two buffers hold received frames, so a good frame is lost only if both are full when it starts.

    A buffer that software frees at almost the same moment may or may not count as free, because the news
    crosses between two clocks. self.full therefore holds every possible number of full buffers.
    """

    def build_phase(self):
        self.events = uvm_tlm_analysis_fifo("events", self)
        self.tx_pin = uvm_tlm_analysis_fifo("tx_pin", self)

    async def run_phase(self):
        self.cfg = ConfigDB().get(self, "", "CFG")
        self.coverage = self.get_parent().coverage
        self.failures = []
        self.full = {0}
        self.stored = {False}
        self.freed_at = -1e9
        self.expect_rx = collections.deque()        # (frame, certain)
        self.expect_tx = collections.deque()
        self.bad = self.dropped = self.delivered = self.sent = self.skipped = 0
        self.status = self.length = 0
        self.buffer = 0
        self.rx_words, self.tx_buffer = {}, bytearray(2048)
        cocotb.start_soon(self.watch_tx())
        while True:
            item = await self.events.get()
            if isinstance(item, Start):
                self.start()
            elif isinstance(item, Finish):
                self.finish(item)
            elif item.port == "rxbuf":
                self.rx_words[item.addr] = item.data
            elif item.port == "txbuf":
                self.tx_buffer[item.addr:item.addr + 4] = item.data.to_bytes(4, "little")
            else:
                self.register(item)

    def check(self, ok, message):
        if not ok:
            self.failures.append(message)
            self.logger.error(message)

    def start(self):
        full = set(self.full)
        if get_sim_time("ps") - self.freed_at < 8 * self.cfg.rx_ps + 80_000:
            full |= {n + 1 for n in full if n < 2}
        self.stored = {n < 2 for n in full}

    def finish(self, item):
        cover = self.coverage.hit
        if not item.good:
            self.bad += 1
            size = len(item.data) - FCS
            cover("damage", "error signal" if item.error else "short" if size < MIN_FRAME else
                  "long" if size > MAX_FRAME else "checksum")
            return
        frame = item.data[:-FCS]
        to = {self.cfg.mac: "us", BROADCAST: "everyone"}.get(frame[:6], "others")
        cover("address", (to, self.cfg.promiscuous))
        if to == "others" and not self.cfg.promiscuous:
            self.skipped += 1
            return
        cover("rx size", len(frame) if len(frame) in (MIN_FRAME, MAX_FRAME) else len(frame) % 4)
        cover("stray nibble", item.stray)
        cover("speed", self.cfg.fast)
        cover("rx while sending", bool(self.expect_tx))
        cover("both buffers full", self.stored == {False})
        if self.stored == {False}:
            self.dropped += 1
            return
        self.expect_rx.append((frame, self.stored == {True}))
        self.full = {min(n + 1, 2) for n in self.full} | (self.full if False in self.stored else set())

    def register(self, item):
        if item.addr == m.STATUS and not item.write:
            self.status = item.data
        elif item.addr == m.RXLEN and not item.write:
            self.length = item.data
        elif item.addr == m.RXFREE and item.write:
            self.received()
        elif item.addr == m.TXLEN and item.write:
            self.check(not self.status & m.TX_BUSY, "the test sent a frame while the MAC was busy")
            frame = bytes(self.tx_buffer[m.OFFSET:m.OFFSET + item.data])
            self.expect_tx.append(frame.ljust(MIN_FRAME, b"\0"))
            self.coverage.hit("tx size", item.data if item.data == MAX_FRAME else
                              "padded" if item.data < MIN_FRAME else item.data % 4)
        elif item.addr == m.RXBAD and not item.write:
            self.check(item.data == self.bad & 0xFFFF, f"RXBAD is {item.data}, want {self.bad}")
        elif item.addr == m.RXDROP and not item.write:
            # Read only when everything is quiet. What is still expected was lost.
            while self.expect_rx:
                self.lose()
            self.full = {0}
            self.check(item.data == self.dropped & 0xFFFF,
                       f"RXDROP is {item.data}, want {self.dropped}")

    def lose(self):
        frame, certain = self.expect_rx.popleft()
        self.check(not certain, f"a frame of {len(frame)} bytes was lost while a buffer was free")
        self.dropped += 1

    def received(self):
        base = 0x800 * self.buffer
        self.check(bool(self.status & m.RX_VALID), "the test freed a buffer without a frame")
        self.check(bool(self.status & m.RX_INDEX) == bool(self.buffer), "wrong buffer")
        data = b"".join(self.rx_words.get(base + a, 0).to_bytes(4, "little")
                        for a in range(0, m.OFFSET + self.length, 4))
        frame = data[m.OFFSET:m.OFFSET + self.length]
        while self.expect_rx and self.expect_rx[0][0] != frame and not self.expect_rx[0][1]:
            self.lose()
        if self.expect_rx:
            want, _ = self.expect_rx.popleft()
            self.check(frame == want, f"received {frame.hex()}, want {want.hex()}")
        else:
            self.check(False, f"received {len(frame)} bytes that nobody sent")
        self.delivered += 1
        self.buffer ^= 1
        self.rx_words.clear()
        self.freed_at = get_sim_time("ps")
        self.full = {max(n - 1, 0) for n in self.full}

    async def watch_tx(self):
        while True:
            got = await self.tx_pin.get()
            self.check(got.good, f"sent a malformed frame: {got}")
            self.check(got.gap >= 24, f"only {got.gap} clocks between frames")
            if self.expect_tx:
                want = self.expect_tx.popleft()
                self.check(got.frame == want, f"sent {got.frame.hex()}, want {want.hex()}")
            else:
                self.check(False, "sent a frame that nobody asked for")
            self.sent += 1

    def check_phase(self):
        self.check(not self.expect_tx, f"{len(self.expect_tx)} frames never sent")
        self.check(not self.expect_rx, f"{len(self.expect_rx)} frames never read")

    def report_phase(self):
        self.logger.info("sent %d; received %d, damaged %d, lost %d, for others %d", self.sent,
                         self.delivered, self.bad, self.dropped, self.skipped)
        assert self.sent and self.delivered and self.bad and self.dropped, "too little traffic"
        assert not self.failures, f"{len(self.failures)} scoreboard failures"


class Coverage(uvm_component):
    GOALS = (
        [("damage", d) for d in ("error signal", "short", "long", "checksum")] +
        [("address", (to, p)) for to in ("us", "everyone", "others") for p in (False, True)] +
        [("rx size", s) for s in (MIN_FRAME, MAX_FRAME, 0, 1, 2, 3)] +
        [("tx size", s) for s in ("padded", MAX_FRAME, 0, 1, 2, 3)] +
        [(what, yes) for what in ("stray nibble", "speed", "rx while sending", "both buffers full")
         for yes in (False, True)]
    )

    def build_phase(self):
        self.hits = collections.Counter()

    def hit(self, what, value):
        self.hits[what, value] += 1

    def report_phase(self):
        self.missing = [goal for goal in self.GOALS if not self.hits[goal]]
        self.logger.info("functional coverage %d/%d, missing %s",
                         len(self.GOALS) - len(self.missing), len(self.GOALS), self.missing)


class EthEnv(uvm_env):
    def build_phase(self):
        dut = cocotb.top
        self.regs = ApbAgent("regs", self, dut.apb_i, dut.apb_o)
        self.rxbuf = ApbAgent("rxbuf", self, dut.rxbuf_i, dut.rxbuf_o)
        self.txbuf = ApbAgent("txbuf", self, dut.txbuf_i, dut.txbuf_o)
        self.mii = MiiAgent("mii", self)
        self.coverage = Coverage("coverage", self)
        self.scoreboard = Scoreboard("scoreboard", self)

    def connect_phase(self):
        for source in (self.regs.monitor, self.rxbuf.monitor, self.txbuf.monitor,
                       self.mii.rx_monitor):
            source.ap.connect(self.scoreboard.events.analysis_export)
        self.mii.tx_monitor.ap.connect(self.scoreboard.tx_pin.analysis_export)


class ConfigureSequence(RegisterSequence):
    def __init__(self, name, cfg):
        super().__init__(name)
        self.cfg = cfg

    async def body(self):
        await self.write(m.CTRL, 0)
        await self.write(m.MACLO, int.from_bytes(self.cfg.mac[2:], "big"))
        await self.write(m.MACHI, int.from_bytes(self.cfg.mac[:2], "big"))
        await self.write(m.CTRL, m.RX_ON | m.RX_IRQ | m.PROMISCUOUS * self.cfg.promiscuous)


class CountersSequence(RegisterSequence):
    async def body(self):
        await self.read(m.RXBAD)
        await self.read(m.RXDROP)


class BufferSequence(RegisterSequence):
    """Reads or writes a list of (address, data) pairs."""

    def __init__(self, name, items, write):
        super().__init__(name)
        self.items, self.is_write = items, write

    async def body(self):
        for addr, data in self.items:
            await (self.write(addr, data) if self.is_write else self.read(addr))


class ReceiveSequence(RegisterSequence):
    """Reads frames as an interrupt handler does, until it is told that there are no more."""

    def __init__(self, name, cfg, buffer_sequencer):
        super().__init__(name)
        self.cfg, self.buffer_sequencer = cfg, buffer_sequencer
        self.stop = False

    async def body(self):
        while True:
            status = await self.read(m.STATUS)
            if not status & m.RX_VALID:
                if self.stop:
                    return
                await ClockCycles(cocotb.top.clk_i, 20)
                continue
            if self.cfg.reader_delay:
                await ClockCycles(cocotb.top.clk_i, random.randint(1, self.cfg.reader_delay))
            length = await self.read(m.RXLEN)
            base = 0x800 if status & m.RX_INDEX else 0
            words = [(base + a, 0) for a in range(0, m.OFFSET + length, 4)]
            random.shuffle(words)
            await BufferSequence("read", words, False).start(self.buffer_sequencer)
            await self.write(m.RXFREE, 0)


class TransmitSequence(RegisterSequence):
    def __init__(self, name, count, buffer_sequencer):
        super().__init__(name)
        self.count, self.buffer_sequencer = count, buffer_sequencer

    async def body(self):
        for _ in range(self.count):
            size = random.choice((MAX_FRAME, 14, 59, 60, 61, *[random.randint(14, 300)] * 8))
            data = random.randbytes(m.OFFSET + size + 3)
            words = [(a, int.from_bytes(data[a:a + 4], "little"))
                     for a in range(0, m.OFFSET + size, 4)]
            await BufferSequence("load", words, True).start(self.buffer_sequencer)
            await self.write(m.TXLEN, size)
            while await self.read(m.STATUS) & m.TX_BUSY:
                await ClockCycles(cocotb.top.clk_i, 10)


class WireSequence(uvm_sequence):
    """Frames towards the MAC: mostly good, some damaged, some for others."""

    def __init__(self, name, cfg, count):
        super().__init__(name)
        self.cfg, self.count = cfg, count

    def address(self):
        near = bytearray(self.cfg.mac)
        near[random.randrange(6)] ^= 1 << random.randrange(8)
        return random.choice((*[self.cfg.mac] * 6, BROADCAST, bytes(near), random.randbytes(6)))

    async def body(self):
        for _ in range(self.count):
            size = random.choice((MIN_FRAME, MAX_FRAME, *[random.randint(MIN_FRAME, 300)] * 8))
            damage = {}
            kind = random.random()
            if kind < 0.05:
                damage["bad_fcs"] = True
            elif kind < 0.10:
                damage["error_at"] = random.randrange(2 * (size + FCS))
            elif kind < 0.14:
                size = random.randint(6, MIN_FRAME - 1)
            elif kind < 0.17:
                size = random.randint(MAX_FRAME + 1, 2200)
            elif kind < 0.25:
                damage["stray_nibble"] = True
            elif kind < 0.28:
                damage["preamble"] = [5] * random.randint(1, 6) + [3, 5, 0xD]   # not a frame
            elif kind < 0.40:
                damage["preamble"] = [5] * random.randint(1, 20) + [0xD]
            gap = random.choice((12, 24, 24, 24, 100, 1500))
            item = FrameItem("frame", self.address() + random.randbytes(size - 6), gap, **damage)
            await self.start_item(item)
            await self.finish_item(item)


class EthBaseTest(uvm_test):
    rounds = 15
    frames = 30

    def build_phase(self):
        self.cfg = EthConfig()
        self.cfg.randomize(0)
        ConfigDB().set(None, "*", "CFG", self.cfg)
        self.env = EthEnv("env", self)

    def start_clock(self, clk, period):
        return cocotb.start_soon(Clock(clk, period, "ps").start(start_high=False))

    async def run_phase(self):
        self.raise_objection()
        dut, env = cocotb.top, self.env
        dut.phy_ready_i.value, dut.phy_led_ni.value, dut.phy_int_i.value = 1, 1, 0
        dut.mdio_i.value = 1
        dut.dma_re_i.value = dut.dma_we_i.value = 0
        self.start_clock(dut.clk_i, 40_000)
        clocks = [self.start_clock(dut.clk_rx_i, self.cfg.rx_ps),
                  self.start_clock(dut.clk_tx_i, self.cfg.tx_ps)]
        await reset(dut, dut.clk_i, dut.rst_ni)
        for index in range(self.rounds):
            self.cfg.randomize(index)
            for clock, clk in zip(clocks, (dut.clk_rx_i, dut.clk_tx_i), strict=True):
                await FallingEdge(clk)
                clock.cancel()
            clocks = [self.start_clock(dut.clk_rx_i, self.cfg.rx_ps),
                      self.start_clock(dut.clk_tx_i, self.cfg.tx_ps)]
            await ConfigureSequence("configure", self.cfg).start(env.regs.sequencer)
            await ClockCycles(dut.clk_rx_i, 6)
            count = self.frames if self.cfg.fast else self.frames // 3
            reader = ReceiveSequence("receive", self.cfg, env.rxbuf.sequencer)
            tasks = [cocotb.start_soon(s) for s in (
                reader.start(env.regs.sequencer),
                TransmitSequence("transmit", count, env.txbuf.sequencer).start(env.regs.sequencer))]
            await WireSequence("wire", self.cfg, count).start(env.mii.sequencer)
            await ClockCycles(dut.clk_rx_i, 20)
            reader.stop = True
            for task in tasks:
                await task
            await Timer(2, "us")
            await CountersSequence("counters").start(env.regs.sequencer)
        self.drop_objection()
