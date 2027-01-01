# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Ethernet MAC: directed tests. Random two-way traffic is in verification/pyuvm/eth."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer, with_timeout
from common import eth_mac as m
from common.eth_mac import Mac
from common.ethernet import PREAMBLE
from common.regcheck import check_registers


def make_frame(size, dst=m.OUR_MAC):
    return dst + random.randbytes(size - 6)


async def expect_good(mac, frame):
    await mac.source.send(frame)
    assert await mac.receive() == frame


@cocotb.test()
async def registers(dut):
    mac = Mac(dut)
    await mac.start()
    assert await mac.regs.read(m.CTRL) == m.RX_ON
    assert await mac.regs.read(m.MACLO) == 0x22334455
    assert await mac.regs.read(m.MACHI) == 0x0211
    assert await mac.status() == m.LED_N | m.READY
    dut.phy_led_ni.value, dut.phy_ready_i.value, dut.phy_int_i.value = 0, 0, 1
    assert await mac.status() == m.PHY_INT
    assert await mac.regs.read(0x100) == 0
    # The buffers allow whole-word writes to one and reads of the other only.
    assert (await mac.rxbuf.write(0, 0)).error
    assert (await mac.txbuf.access(0, 0)).error
    assert (await mac.txbuf.write(0, 0, strb=1)).error
    assert (await mac.txbuf.write(0x800, 0)).error


@cocotb.test()
async def receive_sizes(dut):
    mac = Mac(dut)
    await mac.start()
    for size in (60, 61, 62, 63, 64, 65, 600, 1023, 1024, 1513, 1514):
        await expect_good(mac, make_frame(size))
    assert await mac.regs.read(m.RXBAD) == 0


@cocotb.test()
async def receive_addresses(dut):
    mac = Mac(dut)
    await mac.start()
    others = [m.OUR_MAC[:i] + bytes([m.OUR_MAC[i] ^ 1 << random.randrange(8)]) + m.OUR_MAC[i + 1:]
              for i in range(6)] + [bytes.fromhex("01005e000001"), b"\xff" * 5 + b"\xfe"]
    await expect_good(mac, make_frame(60, b"\xff" * 6))
    for dst in others:
        await mac.source.send(make_frame(60, dst))
        assert await mac.receive(200) is None
    assert await mac.regs.read(m.RXBAD) == 0
    assert await mac.regs.read(m.RXDROP) == 0
    await mac.regs.write(m.CTRL, m.RX_ON | m.PROMISCUOUS)
    for dst in others:
        await expect_good(mac, make_frame(60, dst))


@cocotb.test()
async def damaged_frames(dut):
    """Each kind of damage is counted and dropped, and the next good frame still arrives."""
    mac = Mac(dut)
    await mac.start()
    frame = make_frame(100)
    damaged = [dict(bad_fcs=True), dict(error_at=0), dict(error_at=150), dict(error_at=207)]
    count = 0
    for kwargs in damaged:
        await mac.source.send(frame, **kwargs)
        count += 1
        await expect_good(mac, make_frame(60))
        assert await mac.regs.read(m.RXBAD) == count, kwargs
    for size in (6, 14, 59, 1515, 1600, 3000):
        await mac.source.send(make_frame(size))
        count += 1
        await expect_good(mac, make_frame(60))
        assert await mac.regs.read(m.RXBAD) == count, size
    # Cut short, so the check sequence is missing
    await mac.source.send(frame[:80], raw=True)
    count += 1
    assert await mac.receive(200) is None
    assert await mac.regs.read(m.RXBAD) == count
    # Whole bytes are fine, so a stray half byte at the end is allowed.
    await mac.source.send(frame, stray_nibble=True)
    assert await mac.receive() == frame


@cocotb.test()
async def preambles(dut):
    mac = Mac(dut)
    await mac.start()
    frame = make_frame(60)
    # A PHY may lose some of the preamble.
    for preamble in (PREAMBLE[-2:], PREAMBLE[-5:], [5] * 40 + [0xD]):
        await mac.source.send(frame, preamble=preamble)
        assert await mac.receive() == frame
    for preamble in ([5, 5, 3, 5, 5, 0xD], [0] * 16):
        await mac.source.send(frame, preamble=preamble)
        assert await mac.receive(200) is None
    await mac.source.send(b"", raw=True, preamble=[5] * 10)
    await expect_good(mac, frame)


@cocotb.test()
async def full_buffers(dut):
    mac = Mac(dut)
    await mac.start()
    for _ in range(3):
        kept = [make_frame(random.randrange(60, 200)) for _ in range(2)]
        for frame in kept + [make_frame(90), make_frame(90)]:
            await mac.source.send(frame)
        assert await mac.receive() == kept[0]
        assert await mac.receive() == kept[1]
        assert await mac.receive(300) is None
    assert await mac.regs.read(m.RXDROP) == 6
    assert await mac.regs.read(m.RXBAD) == 0
    await mac.regs.write(m.RXFREE, 0)      # nothing to free
    await expect_good(mac, make_frame(60))


@cocotb.test()
async def counters_wrap(dut):
    """Both counters have 16 bits. They start just before a carry here, because 65536 frames take too long."""
    mac = Mac(dut)
    await mac.start()
    for before, after in ((0x0FFF, 0x1000), (0x7FFF, 0x8000), (0xFFFF, 0)):
        dut.bad_cnt_q.value = dut.drop_cnt_q.value = before
        await mac.source.send(make_frame(60), bad_fcs=True)
        kept = [make_frame(60), make_frame(60)]
        for frame in [*kept, make_frame(60)]:
            await mac.source.send(frame)
        assert [await mac.receive(), await mac.receive()] == kept
        assert await mac.regs.read(m.RXBAD) == after
        assert await mac.regs.read(m.RXDROP) == after


@cocotb.test()
async def buffer_addresses(dut):
    """Only bits 11:2 of an address choose a word of the buffers."""
    mac = Mac(dut)
    await mac.start()
    for value in (0xFFFF_FFFF, 0):
        assert (await mac.rxbuf.write(0xFFFF_F003, value)).error
    frame = make_frame(1514)
    for _ in range(2):
        await mac.source.send(frame)
    data = bytes(m.OFFSET) + frame
    for base in (0, 0x800):
        for a in range(0, len(data), 4):
            word = int.from_bytes(data[a:a + 4], "little")
            known = 0xFFFF_0000 if a == 0 else 0xFFFF_FFFF      # the frame starts at byte 2
            assert await mac.rxbuf.read(0xFFFF_F003 | base | a) & known == word & known
            assert not (await mac.txbuf.write(0xFFFF_F003 | a, word)).error
    await mac.regs.write(m.TXLEN, len(frame))
    got = await with_timeout(mac.sink.frames.get(), 200, "us")
    assert got.good and got.frame == frame


@cocotb.test()
async def copy_engine_port(dut):
    """The copy engine reads both receive buffers and fills the transmit buffer. The CPU's accesses go first."""
    mac = Mac(dut)
    await mac.start()
    frames = [make_frame(1514) for _ in range(2)]
    for frame in frames:
        await mac.source.send(frame)
    await ClockCycles(dut.clk_i, 20)
    await FallingEdge(dut.clk_i)
    for index, frame in enumerate(frames):
        data = b""
        for word in range(379):
            dut.dma_re_i.value, dut.dma_raddr_i.value = 1, index << 9 | word
            await FallingEdge(dut.clk_i)
            data += int(dut.dma_rdata_o.value).to_bytes(4, "little")
        dut.dma_re_i.value = 0
        assert data[m.OFFSET:] == frame
    data = bytes(m.OFFSET) + frames[1]
    for word in range(379):
        dut.dma_we_i.value, dut.dma_waddr_i.value = 1, word
        dut.dma_wdata_i.value = int.from_bytes(data[4 * word:4 * word + 4], "little")
        await FallingEdge(dut.clk_i)
    dut.dma_we_i.value, dut.dma_waddr_i.value = 0, 0
    await mac.regs.write(m.TXLEN, 1514)
    got = await with_timeout(mac.sink.frames.get(), 200, "us")
    assert got.good and got.frame == frames[1]

    # An access of the CPU at the same time
    async def watch(busy):
        for _ in range(10):
            await FallingEdge(dut.clk_i)
            if int(busy.value):
                return
        raise AssertionError("the engine is not told to wait")

    dut.dma_re_i.value, dut.dma_raddr_i.value = 1, 1
    task = cocotb.start_soon(watch(dut.dma_rbusy_o))
    assert await mac.rxbuf.read(0x804) == int.from_bytes((bytes(m.OFFSET) + frames[1])[4:8], "little")
    await task
    dut.dma_re_i.value = 0
    task = cocotb.start_soon(watch(dut.dma_wbusy_o))
    await mac.txbuf.write(0, 0)
    await task


@cocotb.test()
async def receive_disabled(dut):
    mac = Mac(dut)
    await mac.start(ctrl=0)
    await mac.source.send(make_frame(60))
    # Enabling in the middle of a frame must not deliver the rest of it.
    task = cocotb.start_soon(mac.source.send(make_frame(300)))
    await ClockCycles(dut.clk_rx_i, 200)
    await mac.regs.write(m.CTRL, m.RX_ON)
    await task
    assert await mac.receive(200) is None
    assert await mac.regs.read(m.RXBAD) == 0
    await expect_good(mac, make_frame(60))


@cocotb.test()
async def transmit_sizes(dut):
    mac = Mac(dut)
    await mac.start()
    for size in (14, 42, 59, 60, 61, 62, 63, 64, 600, 1514):
        frame = make_frame(size)
        await mac.transmit(frame)
        got = await with_timeout(mac.sink.frames.get(), 200, "us")
        assert got.good, size
        assert got.frame == frame + bytes(max(0, 60 - size)), size


@cocotb.test()
async def transmit_while_busy(dut):
    mac = Mac(dut)
    await mac.start()
    frame = make_frame(200)
    await mac.transmit(frame)
    await mac.regs.write(m.TXLEN, 70)      # ignored
    assert await mac.status() & m.TX_BUSY
    got = await with_timeout(mac.sink.frames.get(), 200, "us")
    assert got.good and got.frame == frame
    await Timer(20, "us")
    assert mac.sink.frames.empty()
    assert not await mac.status() & m.TX_BUSY


@cocotb.test()
async def transmit_gap(dut):
    """Frames sent as fast as possible still have the 96-bit gap, and not much more."""
    mac = Mac(dut)
    await mac.start()
    frame = make_frame(60)
    await mac.load(frame)
    for _ in range(4):
        while await mac.status() & m.TX_BUSY:
            pass
        await mac.regs.write(m.TXLEN, 60)
    gaps = [(await with_timeout(mac.sink.frames.get(), 200, "us")).gap for _ in range(4)][1:]
    assert all(24 <= gap <= 45 for gap in gaps), gaps


@cocotb.test()
async def ten_megabit(dut):
    mac = Mac(dut)
    await mac.start(rx_ns=400.4, tx_ns=399.6)
    frame = make_frame(70)
    await mac.source.send(frame)
    assert await mac.receive() == frame
    await mac.transmit(frame)
    got = await with_timeout(mac.sink.frames.get(), 300, "us")
    assert got.good and got.frame == frame


@cocotb.test()
async def interrupts(dut):
    mac = Mac(dut)
    await mac.start()
    frame = make_frame(60)
    await mac.source.send(frame)
    await ClockCycles(dut.clk_i, 10)
    assert dut.irq_o.value == 0
    await mac.regs.write(m.CTRL, m.RX_ON | m.RX_IRQ)
    assert dut.irq_o.value == 1
    assert await mac.receive() == frame
    assert dut.irq_o.value == 0
    await mac.regs.write(m.CTRL, m.RX_ON | m.TX_IRQ)
    assert dut.irq_o.value == 1
    await mac.transmit(frame)
    assert dut.irq_o.value == 0
    await with_timeout(mac.sink.frames.get(), 200, "us")
    await ClockCycles(dut.clk_i, 40)
    assert dut.irq_o.value == 1


@cocotb.test()
async def mdio_pins(dut):
    mac = Mac(dut)
    await mac.start()
    for value in range(8):
        await mac.regs.write(m.MDIO, value)
        oe, o = int(dut.mdio_o.value) & 1, int(dut.mdio_o.value) >> 1
        assert (int(dut.mdc_o.value), o, oe) == (value & 1, value >> 1 & 1, value >> 2 & 1)
        dut.mdio_i.value = value & 1
        await ClockCycles(dut.clk_i, 4)
        assert await mac.regs.read(m.MDIO) == value | (value & 1) << 3


@cocotb.test()
async def reset_during_traffic(dut):
    """A watchdog reset can come at any time. The MAC must work normally afterwards."""
    mac = Mac(dut)
    await mac.start()
    for _ in range(10):
        await mac.transmit(make_frame(300))
        task = cocotb.start_soon(mac.source.send(make_frame(300)))
        await Timer(random.randrange(100, 30_000), "ns")
        dut.rst_ni.value = 0
        await Timer(random.randrange(30, 130), "ns")
        dut.rst_ni.value = 1
        await task
        await mac.configure(m.RX_ON)
        assert not await mac.status() & (m.RX_VALID | m.TX_BUSY | m.RX_INDEX)
        await expect_good(mac, make_frame(60))
        while not mac.sink.frames.empty():
            mac.sink.frames.get_nowait()
        frame = make_frame(60)
        await mac.transmit(frame)
        got = await with_timeout(mac.sink.frames.get(), 100, "us")
        while got.frame != frame:          # the cut-off frame may come out first
            assert not got.good
            got = await with_timeout(mac.sink.frames.get(), 100, "us")
        assert got.good


@cocotb.test()
async def register_map(dut):
    dut.phy_ready_i.value, dut.phy_led_ni.value, dut.phy_int_i.value = 1, 1, 0
    dut.mdio_i.value, dut.mii_rx_i.value = 1, 0
    dut.dma_re_i.value = dut.dma_we_i.value = 0
    for clk in (dut.clk_rx_i, dut.clk_tx_i):
        cocotb.start_soon(Clock(clk, 40, "ns").start(start_high=False))
    await check_registers(dut, "eth")
