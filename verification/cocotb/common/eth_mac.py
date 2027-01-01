# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Register map of apb_eth, and a driver for it over its three APB ports."""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

from common.bus import ApbManager, reset
from common.ethernet import MiiSink, MiiSource

CTRL, STATUS, RXLEN, RXFREE, TXLEN = 0x00, 0x04, 0x08, 0x0C, 0x10
MACLO, MACHI, MDIO, RXBAD, RXDROP = 0x14, 0x18, 0x1C, 0x20, 0x24
RX_ON, PROMISCUOUS, RX_IRQ, TX_IRQ = 1, 2, 4, 8
LED_N, READY, RX_VALID, TX_BUSY, RX_INDEX, PHY_INT = 1, 2, 4, 8, 16, 32

OUR_MAC = bytes.fromhex("021122334455")
OFFSET = 2      # frames start here in each buffer


class Mac:
    def __init__(self, dut):
        self.dut = dut
        self.regs = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
        self.rxbuf = ApbManager(dut.clk_i, dut.rxbuf_i, dut.rxbuf_o)
        self.txbuf = ApbManager(dut.clk_i, dut.txbuf_i, dut.txbuf_o)
        self.source = MiiSource(dut.clk_rx_i, dut.mii_rx_i)
        self.sink = MiiSink(dut.clk_tx_i, dut.mii_tx_o)

    async def start(self, ctrl=RX_ON, rx_ns=40.2, tx_ns=39.8):
        """Starts the clocks, resets the MAC and sets the address."""
        dut = self.dut
        dut.phy_ready_i.value, dut.phy_led_ni.value, dut.phy_int_i.value = 1, 1, 0
        dut.mdio_i.value = 1
        dut.dma_re_i.value = dut.dma_we_i.value = 0
        for clk, period in ((dut.clk_i, 40), (dut.clk_rx_i, rx_ns), (dut.clk_tx_i, tx_ns)):
            cocotb.start_soon(Clock(clk, round(period * 1000 / 2) * 2, "ps").start(start_high=False))
        await reset(dut, dut.clk_i, dut.rst_ni)
        await self.configure(ctrl)
        cocotb.start_soon(self.sink.run())

    async def configure(self, ctrl):
        await self.regs.write(MACLO, int.from_bytes(OUR_MAC[2:], "big"))
        await self.regs.write(MACHI, int.from_bytes(OUR_MAC[:2], "big"))
        await self.regs.write(CTRL, ctrl)
        await ClockCycles(self.dut.clk_rx_i, 6)

    async def status(self):
        return await self.regs.read(STATUS)

    async def receive(self, clocks=4000):
        """The next received frame, or None if none arrives."""
        for _ in range(clocks // 3):
            status = await self.status()
            if status & RX_VALID:
                break
        else:
            return None
        length = await self.regs.read(RXLEN)
        base = 0x800 if status & RX_INDEX else 0
        words = [await self.rxbuf.read(base + a) for a in range(0, OFFSET + length, 4)]
        await self.regs.write(RXFREE, 0)
        data = b"".join(w.to_bytes(4, "little") for w in words)
        return data[OFFSET:OFFSET + length]

    async def load(self, frame):
        data = bytes(OFFSET) + frame
        data += bytes(-len(data) % 4)
        for a in range(0, len(data), 4):
            assert not (await self.txbuf.write(a, int.from_bytes(data[a:a + 4], "little"))).error

    async def transmit(self, frame):
        while await self.status() & TX_BUSY:
            pass
        await self.load(frame)
        await self.regs.write(TXLEN, len(frame))
