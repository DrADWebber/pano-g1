# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Boots the Zephyr panel sample and talks to it through the pins."""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Timer, with_timeout
from common.bus import reset
from common.serial import SerialDriver, SerialMonitor

BIT_NS = 1e9 / 115200


class Terminal:
    def __init__(self, dut):
        self.driver = SerialDriver(dut.uart_rx_i, BIT_NS)
        self.monitor = SerialMonitor(dut.uart_tx_o, BIT_NS)
        self.text = ""
        cocotb.start_soon(self._collect())

    async def _collect(self):
        while True:
            self.text += chr(await self.monitor.receive())

    async def expect(self, wanted, timeout_ms=20):
        async def poll():
            while wanted not in self.text:
                await Timer(10, "us")

        await with_timeout(poll(), timeout_ms, "ms")


@cocotb.test()
async def zephyr_panel(dut):
    dut.gpio_i.value = 0
    leds = []

    async def watch_leds():
        while True:
            await dut.gpio_o.value_change
            leds.append(int(dut.gpio_o.value))

    # Low first, so that no clock edge comes before reset.
    cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
    dut.uart_rx_i.value = 1
    await reset(dut, dut.clk_i, dut.rst_ni)
    # Before the reset, the pin has a random value and could look like a start bit.
    terminal = Terminal(dut)
    cocotb.start_soon(watch_leds())
    await terminal.expect("*** Booting Zephyr OS")
    await terminal.expect("panel: ready")
    assert terminal.text.count("slept ok") == 3
    for led in (1, 2, 4):
        assert led in leds, f"LED value {led} never seen: {leds}"

    # Interrupt-driven receive: the sample echoes in upper case.
    for char in "pano g1":
        await terminal.driver.send(ord(char))
    await terminal.expect("PANO G1")

    # The button lights the blue LED.
    for level in (1, 0, 1, 0):
        dut.gpio_i.value = level
        await Timer(5, "ms")
        assert int(dut.gpio_o.value) >> 2 & 1 == level
