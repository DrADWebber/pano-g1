# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""pyuvm environment for the UART: an APB agent, a serial agent, a scoreboard and coverage.

Random configurations run with random traffic in both directions at once. The monitors only watch
the pins, so the scoreboard does not depend on what the sequences meant to send.
"""

import collections
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer
from common.apb_uvm import ApbAgent, RegisterSequence
from common.bus import reset
from common.serial import SerialDriver, frame_bits
from common.uart_regs import *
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
    uvm_subscriber,
    uvm_test,
    uvm_tlm_analysis_fifo,
)

PARITIES = (None, "even", "odd", "mark", "space")
ERROR_MASK = LSR_PE | LSR_FE | LSR_BI


class UartConfig:
    """The frame format, shared by the sequences and monitors."""

    def __init__(self):
        self._left = {}

    def _deal(self, name, values):
        """Like random.choice, but every value comes once before any comes again."""
        if not self._left.get(name):
            self._left[name] = random.sample(values, len(values))
        return self._left[name].pop()

    def randomize(self):
        self.div = random.randint(1, 4)
        self.frac = random.randrange(64)
        self.bits = self._deal("bits", range(5, 9))
        self.parity = self._deal("parity", PARITIES)
        self.stop = random.randint(1, 2)
        self.fifo = random.random() < 0.8
        self.trigger = self._deal("trigger", range(4))
        self.bit_ns = 16 * (self.div + self.frac / 64) * CLK_NS

    @property
    def format(self):
        return {"bits": self.bits, "parity": self.parity, "stop": self.stop}

    @property
    def mask(self):
        return (1 << self.bits) - 1


class SerialItem(uvm_sequence_item):
    def __init__(self, name="serial_item", data=0, bad_parity=False, bad_stop=False, gap_bits=0):
        super().__init__(name)
        self.data, self.bad_parity, self.bad_stop = data, bad_parity, bad_stop
        self.gap_bits = gap_bits


class SerialPinDriver(uvm_driver):
    async def run_phase(self):
        cfg = ConfigDB().get(self, "", "CFG")
        line = SerialDriver(cocotb.top.rx_i, 1000)
        while True:
            item = await self.seq_item_port.get_next_item()
            line.bit_ns = cfg.bit_ns
            await line.send(item.data, bad_parity=item.bad_parity, bad_stop=item.bad_stop,
                            **cfg.format)
            # The receiver needs the line high to see the next start bit after a framing error.
            await Timer(round((item.gap_bits + 2 * item.bad_stop) * cfg.bit_ns * 1000) + 1, "ps")
            self.seq_item_port.item_done()


class SerialMonitor(uvm_component):
    """Decodes frames on one pin and publishes (data, line status error bits)."""

    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)

    async def run_phase(self):
        cfg = ConfigDB().get(self, "", "CFG")
        is_rx = self.get_name() == "rx_monitor"
        pin = cocotb.top.rx_i if is_rx else cocotb.top.tx_o
        # Registers hold random values before reset, so the pin could look like a start bit.
        await FallingEdge(cocotb.top.rst_ni)
        await RisingEdge(cocotb.top.rst_ni)
        while True:
            while pin.value != 0:
                await pin.value_change
            await Timer(round(cfg.bit_ns * 500), "ps")
            levels = []
            # A 16550 receiver checks only the first stop bit, but the transmitter must send them all.
            stop = 1 if is_rx else cfg.stop
            count = 1 + cfg.bits + (cfg.parity is not None) + stop
            for i in range(count):
                levels.append(int(pin.value))
                if i != count - 1:
                    await Timer(round(cfg.bit_ns * 1000), "ps")
            data = sum(b << i for i, b in enumerate(levels[1:1 + cfg.bits]))
            good = frame_bits(data, cfg.bits, cfg.parity)
            errors = 0
            if cfg.parity is not None and levels[-1 - stop] != good[-2]:
                errors |= LSR_PE
            if 0 in levels[-stop:]:
                errors |= LSR_FE
                if not any(levels):
                    errors |= LSR_BI
            self.ap.write((data, errors))
            while pin.value == 0:
                await pin.value_change


class SerialAgent(uvm_agent):
    def build_phase(self):
        self.sequencer = uvm_sequencer("sequencer", self)
        self.driver = SerialPinDriver("driver", self)
        self.rx_monitor = SerialMonitor("rx_monitor", self)
        self.tx_monitor = SerialMonitor("tx_monitor", self)

    def connect_phase(self):
        self.driver.seq_item_port.connect(self.sequencer.seq_item_export)


class Scoreboard(uvm_component):
    """Bytes written to THR must appear on the TX pin, and frames on RX must be read from RBR."""

    def build_phase(self):
        self.apb = uvm_tlm_analysis_fifo("apb", self)
        self.rx_pin = uvm_tlm_analysis_fifo("rx_pin", self)
        self.tx_pin = uvm_tlm_analysis_fifo("tx_pin", self)

    async def run_phase(self):
        self.cfg = ConfigDB().get(self, "", "CFG")
        self.expect_tx, self.expect_rx = collections.deque(), collections.deque()
        self.dlab = False
        self.status = None
        self.tx_count = self.rx_count = self.error_count = 0
        self.failures = []
        cocotb.start_soon(self.watch_rx())
        cocotb.start_soon(self.watch_tx())
        while True:
            item = await self.apb.get()
            if item.addr == LCR and item.write:
                self.dlab = bool(item.data & 0x80)
            elif item.addr == THR and not self.dlab and item.write:
                self.expect_tx.append(item.data & self.cfg.mask)
            elif item.addr == LSR and not item.write:
                self.status = item.data
            elif item.addr == RBR and not self.dlab and not item.write:
                self.check_rx(item.data)

    def check(self, ok, message):
        if not ok:
            self.failures.append(message)
            self.logger.error(message)

    async def watch_rx(self):
        while True:
            self.expect_rx.append(await self.rx_pin.get())

    async def watch_tx(self):
        while True:
            data, errors = await self.tx_pin.get()
            self.check(errors == 0, f"TX frame {data:#x} has errors {errors:#x}")
            if not self.expect_tx:
                self.check(False, f"TX sent {data:#x}, which was never written")
                continue
            want = self.expect_tx.popleft()
            self.check(data == want, f"TX sent {data:#x}, want {want:#x}")
            self.tx_count += 1

    def check_rx(self, data):
        if self.status is None or not self.status & LSR_DR:
            return  # the sequence reads RBR only after seeing DR
        if not self.expect_rx:
            self.check(False, f"RX read {data:#x}, but nothing was received")
            return
        want, errors = self.expect_rx.popleft()
        self.check(data == want, f"RX read {data:#x}, want {want:#x}")
        self.check(self.status & ERROR_MASK == errors,
                   f"RX {data:#x} flags {self.status & ERROR_MASK:#x}, want {errors:#x}")
        self.check(not self.status & LSR_OE, "unexpected overrun")
        self.rx_count += 1
        self.error_count += errors != 0
        self.status = None

    def check_phase(self):
        self.check(not self.expect_tx, f"{len(self.expect_tx)} bytes never sent")
        self.check(not self.expect_rx, f"{len(self.expect_rx)} frames never read")

    def report_phase(self):
        self.logger.info("sent %d, received %d, of which %d with errors", self.tx_count,
                         self.rx_count, self.error_count)
        assert self.tx_count and self.rx_count, "no traffic"
        assert not self.failures, f"{len(self.failures)} scoreboard failures"


class Coverage(uvm_subscriber):
    """Functional coverage of frame formats, FIFO modes and interrupt causes."""

    def build_phase(self):
        super().build_phase()
        self.hits = collections.Counter()

    def write(self, item):
        if item.addr == IIR and not item.write:
            self.hits["iir", item.data & 0xF] += 1
        if item.addr == LSR and not item.write:
            for bit in (LSR_PE, LSR_FE, LSR_BI, LSR_FIFOERR):
                if item.data & bit:
                    self.hits["lsr", bit] += 1

    def sample_config(self, cfg):
        self.hits["bits", cfg.bits] += 1
        self.hits["parity", cfg.parity] += 1
        self.hits["stop", cfg.stop] += 1
        self.hits["fifo", cfg.fifo] += 1
        self.hits["trigger", cfg.trigger] += 1

    GOALS = (
        [("bits", b) for b in range(5, 9)] + [("parity", p) for p in PARITIES] +
        [("stop", s) for s in (1, 2)] + [("fifo", f) for f in (True, False)] +
        [("trigger", t) for t in range(4)] +
        [("iir", i) for i in (IIR_NONE, IIR_THRE, IIR_DATA, IIR_LINE, IIR_TIMEOUT)] +
        [("lsr", b) for b in (LSR_PE, LSR_FE, LSR_BI, LSR_FIFOERR)]
    )

    def report_phase(self):
        missing = [goal for goal in self.GOALS if not self.hits[goal]]
        self.logger.info("functional coverage %d/%d, missing %s",
                         len(self.GOALS) - len(missing), len(self.GOALS), missing)
        self.missing = missing


class UartEnv(uvm_env):
    def build_phase(self):
        self.apb = ApbAgent("apb", self, cocotb.top.apb_i, cocotb.top.apb_o)
        self.serial = SerialAgent("serial", self)
        self.scoreboard = Scoreboard("scoreboard", self)
        self.coverage = Coverage("coverage", self)

    def connect_phase(self):
        self.apb.monitor.ap.connect(self.scoreboard.apb.analysis_export)
        self.apb.monitor.ap.connect(self.coverage.analysis_export)
        self.serial.rx_monitor.ap.connect(self.scoreboard.rx_pin.analysis_export)
        self.serial.tx_monitor.ap.connect(self.scoreboard.tx_pin.analysis_export)


class ConfigureSequence(RegisterSequence):
    def __init__(self, name, cfg):
        super().__init__(name)
        self.cfg = cfg

    async def body(self):
        c = self.cfg
        await configure(self, c.div, c.frac, fifo=c.fifo, trigger=c.trigger, **c.format)


class DriverLikeSequence(RegisterSequence):
    """Moves data the way an interrupt-driven software driver does."""

    def __init__(self, name, cfg, to_send, to_receive):
        super().__init__(name)
        self.cfg, self.to_send, self.to_receive = cfg, to_send, to_receive

    async def body(self):
        irq = cocotb.top.irq_o
        sent = received = 0
        await self.write(IER, 0x7)
        while sent < self.to_send or received < self.to_receive:
            if irq.value == 0:
                await RisingEdge(irq)
            while (cause := await self.read(IIR) & 0xF) != IIR_NONE:
                if cause == IIR_THRE:
                    room = 16 if self.cfg.fifo else 1
                    for _ in range(min(room, self.to_send - sent)):
                        await self.write(THR, random.getrandbits(8))
                        sent += 1
                else:
                    while (await self.read(LSR)) & LSR_DR:
                        await self.read(RBR)
                        received += 1
        await self.write(IER, 0)
        while not (await self.read(LSR)) & LSR_TEMT:
            pass


class SerialSequence(uvm_sequence):
    def __init__(self, name, count, error_rate):
        super().__init__(name)
        self.count, self.error_rate = count, error_rate

    async def body(self):
        for _ in range(self.count):
            data = random.choice((0, 0, 0xFF, *[random.getrandbits(8)] * 5))
            item = SerialItem("frame", data, random.random() < self.error_rate,
                              random.random() < self.error_rate,
                              random.choice((0, 0, 0, 1, 50)))
            await self.start_item(item)
            await self.finish_item(item)


class UartBaseTest(uvm_test):
    rounds = 12
    frames = 40
    error_rate = 0.0

    def build_phase(self):
        self.cfg = UartConfig()
        self.cfg.randomize()
        ConfigDB().set(None, "*", "CFG", self.cfg)
        self.env = UartEnv("env", self)

    async def run_phase(self):
        self.raise_objection()
        dut = cocotb.top
        dut.rx_i.value = 1
        cocotb.start_soon(Clock(dut.clk_i, CLK_NS, "ns").start(start_high=False))
        await reset(dut, dut.clk_i, dut.rst_ni)
        for _ in range(self.rounds):
            self.cfg.randomize()
            self.env.coverage.sample_config(self.cfg)
            await ConfigureSequence("configure", self.cfg).start(self.env.apb.sequencer)
            serial = cocotb.start_soon(
                SerialSequence("serial", self.frames, self.error_rate).start(
                    self.env.serial.sequencer))
            await DriverLikeSequence("traffic", self.cfg, self.frames, self.frames).start(
                self.env.apb.sequencer)
            await serial
            await Timer(round(self.cfg.bit_ns * 3), "ns")
        self.drop_objection()
