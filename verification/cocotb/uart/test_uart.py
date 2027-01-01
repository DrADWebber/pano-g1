# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Directed tests of the 16550 UART. Random traffic is in verification/pyuvm/uart."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time
from common.bus import ApbManager, reset
from common.regcheck import check_registers
from common.serial import SerialDriver, SerialMonitor
from common.uart_regs import *


async def setup(dut, div=2, frac=0, **config):
    cocotb.start_soon(Clock(dut.clk_i, CLK_NS, "ns").start(start_high=False))
    dut.rx_i.value = 1
    bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
    await reset(dut, dut.clk_i, dut.rst_ni)
    bit_ns = await configure(bus, div, frac, **config)
    return bus, SerialDriver(dut.rx_i, bit_ns), SerialMonitor(dut.tx_o, bit_ns)


async def iir(bus):
    return await bus.read(IIR) & 0xF


async def wait_lsr(bus, mask, tries=5000):
    for _ in range(tries):
        value = await bus.read(LSR)
        if value & mask:
            return value
    raise AssertionError(f"LSR never showed {mask:#x}")


@cocotb.test()
async def registers(dut):
    bus, _, _ = await setup(dut)
    for addr, mask in ((SCR, 0xFF), (LCR, 0x7F), (MCR, 0x0F), (IER, 0x0F), (DLF, 0x3F)):
        for value in (0xFF, 0x00, 0xA5, 0x5A):
            await bus.write(addr, value & mask)
            assert await bus.read(addr) == value & mask
    # The divisor is hidden behind DLAB.
    await bus.write(IER, 0x05)
    await bus.write(LCR, 0x83)
    await bus.write(DLM, 0x12)
    await bus.write(DLL, 0x34)
    assert (await bus.read(DLM), await bus.read(DLL)) == (0x12, 0x34)
    await bus.write(LCR, 0x03)
    assert await bus.read(IER) == 0x05
    assert await bus.read(MSR) == 0xB0
    assert await bus.read(0x100) == 0
    # Only byte lane 0 is used.
    await bus.write(SCR, 0x77)
    await bus.write(SCR, 0xFFFF_FF11, strb=0b1110)
    assert await bus.read(SCR) == 0x77


@cocotb.test()
async def baud_rate_accuracy(dut):
    """The average bit length is right to within half a step of the divisor's fraction.

    The step is 1/64, so the error grows with the baud rate: 0.06% at 115200 and 0.46% at 921600.
    The extra 0.15% allows for the clock that the transmitter spends between frames.
    """
    bus, _, _ = await setup(dut)
    for baud in (115200, 230400, 460800, 921600):
        await configure(bus, *divisor(baud))
        # 0x55 falls on every second bit, so 10 frames without gaps give 50 edges, 98 bits apart.
        # One clock of rounding is then below 0.04% at the highest rate.
        async def count_edges():
            await FallingEdge(dut.tx_o)
            start = get_sim_time("ns")
            for _ in range(49):
                await FallingEdge(dut.tx_o)
            return get_sim_time("ns") - start

        edges = cocotb.start_soon(count_edges())
        for _ in range(10):
            await bus.write(THR, 0x55)
        measured = 98 / (await edges * 1e-9)
        dut._log.info("%d baud measured %.0f", baud, measured)
        exact_divisor = 25_000_000 / (16 * baud)
        assert abs(measured / baud - 1) < 0.5 / 64 / exact_divisor + 0.0015
        await wait_lsr(bus, LSR_TEMT)


@cocotb.test()
async def receive_tolerates_baud_mismatch(dut):
    """Frames sent 3.5% too fast or too slow still arrive."""
    bus, driver, _ = await setup(dut, *divisor(115200))
    nominal = driver.bit_ns
    for error in (-0.035, 0.035):
        driver.bit_ns = nominal * (1 + error)
        for data in (0x00, 0xFF, 0x55, 0xA3):
            await driver.send(data)
            assert await wait_lsr(bus, LSR_DR) & 0x1E == 0
            assert await bus.read(RBR) == data


@cocotb.test()
async def receive_errors(dut):
    bus, driver, _ = await setup(dut, parity="even")
    await driver.send(0x3C, parity="even")
    await driver.send(0x3D, parity="even", bad_parity=True)
    await driver.send(0x3E, parity="even", bad_stop=True)
    await Timer(driver.bit_ns * 2, "ns")
    dut.rx_i.value = 0  # break
    await Timer(driver.bit_ns * 15, "ns")
    dut.rx_i.value = 1
    await Timer(driver.bit_ns * 2, "ns")

    for data, flags in ((0x3C, 0), (0x3D, LSR_PE), (0x3E, LSR_FE), (0x00, LSR_FE | LSR_BI)):
        status = await bus.read(LSR)
        assert status & 0x1E == flags, f"{data:#x}: LSR {status:#x}"
        assert await bus.read(LSR) & 0x1E == 0  # reading clears the flags
        assert await bus.read(RBR) == data
    # One break gives one byte, however long it lasts.
    assert await bus.read(LSR) & (LSR_DR | LSR_FIFOERR) == 0


@cocotb.test()
async def fifo_error_flag(dut):
    """LSR bit 7 stays set while an error is anywhere in the FIFO."""
    bus, driver, _ = await setup(dut, parity="odd")
    await driver.send(0x11, parity="odd")
    await driver.send(0x22, parity="odd", bad_parity=True)
    status = await wait_lsr(bus, LSR_FIFOERR)
    assert status & LSR_PE == 0  # the byte at the head is good
    await bus.read(RBR)
    assert await bus.read(LSR) & (LSR_PE | LSR_FIFOERR) == LSR_PE | LSR_FIFOERR
    assert await bus.read(LSR) & (LSR_PE | LSR_FIFOERR) == 0


@cocotb.test()
async def fifo_full_of_errors(dut):
    """The flag for errors in the FIFO stays until the last of 16 has been read."""
    bus, driver, _ = await setup(dut, div=1, parity="even")
    for breaks in (True, False):
        data = [0 if breaks else random.getrandbits(8) for _ in range(16)]
        for byte in data:
            if breaks:
                dut.rx_i.value = 0
                await Timer(driver.bit_ns * 12, "ns")
                dut.rx_i.value = 1
                await Timer(driver.bit_ns * 2, "ns")
            else:
                await driver.send(byte, parity="even", bad_parity=True)
        await Timer(driver.bit_ns, "ns")
        for byte in data:
            assert await bus.read(LSR) & 0x9E == LSR_FIFOERR | (LSR_FE | LSR_BI if breaks else LSR_PE)
            assert await bus.read(RBR) == byte
        assert await bus.read(LSR) & (LSR_DR | 0x9E) == 0


@cocotb.test()
async def slowest_rate(dut):
    """The largest divisor. A whole bit would take a million clocks, so this looks at a sixteenth of one."""
    await setup(dut, div=0xFFFF)
    await RisingEdge(dut.tick)
    start = get_sim_time("ns")
    await RisingEdge(dut.tick)
    assert get_sim_time("ns") - start == 0xFFFF * CLK_NS


@cocotb.test()
async def start_bit_glitch(dut):
    bus, driver, _ = await setup(dut, div=4)
    dut.rx_i.value = 0
    await Timer(driver.bit_ns * 0.3, "ns")
    dut.rx_i.value = 1
    await Timer(driver.bit_ns * 12, "ns")
    assert await bus.read(LSR) & 0x1F == 0
    await driver.send(0x9A)
    await wait_lsr(bus, LSR_DR)
    assert await bus.read(RBR) == 0x9A


@cocotb.test()
async def overrun(dut):
    for fifo, depth in ((True, 16), (False, 1)):
        bus, driver, _ = await setup(dut, div=1, fifo=fifo)
        data = [random.getrandbits(8) for _ in range(depth + 2)]
        for byte in data:
            await driver.send(byte)
        await Timer(driver.bit_ns, "ns")
        assert int(dut.irq_o.value) == 0
        await bus.write(IER, 0x4)
        assert int(dut.irq_o.value) == 1
        assert await iir(bus) == IIR_LINE
        assert await bus.read(LSR) & LSR_OE
        assert int(dut.irq_o.value) == 0
        assert await bus.read(LSR) & LSR_OE == 0
        assert [await bus.read(RBR) for _ in range(depth)] == data[:depth]
        assert await bus.read(LSR) & LSR_DR == 0


@cocotb.test()
async def receive_interrupts(dut):
    """Trigger levels, the timeout for a short burst, and line status priority."""
    for trigger, level in enumerate((1, 4, 8, 14)):
        bus, driver, _ = await setup(dut, div=1, trigger=trigger)
        await bus.write(IER, 0x1)
        for i in range(level):
            assert int(dut.irq_o.value) == 0
            await driver.send(i)
        await Timer(driver.bit_ns, "ns")
        assert int(dut.irq_o.value) == 1
        assert await iir(bus) == IIR_DATA
        await bus.read(RBR)
        assert await iir(bus) == IIR_NONE
        if level > 1:
            await Timer(driver.bit_ns * 41, "ns")
            assert await iir(bus) == IIR_TIMEOUT
            await bus.read(RBR)
            assert await iir(bus) == IIR_NONE
    await bus.write(FCR, 0x3)
    await bus.write(IER, 0x5)
    await driver.send(0x12, bad_stop=True)
    await Timer(driver.bit_ns * 2, "ns")
    assert await iir(bus) == IIR_LINE
    await bus.read(LSR)
    assert await iir(bus) == IIR_DATA


@cocotb.test()
async def transmit_interrupt(dut):
    bus, _, monitor = await setup(dut, div=1)
    await bus.write(IER, 0x2)
    assert await iir(bus) == IIR_THRE  # enabling it while empty raises it
    assert await iir(bus) == IIR_NONE  # and reading it clears it
    received = cocotb.start_soon(monitor.receive())
    await bus.write(THR, 0x42)
    await bus.write(THR, 0x43)
    assert await iir(bus) == IIR_NONE
    await RisingEdge(dut.irq_o)
    assert await received == 0x42
    assert await bus.read(LSR) & (LSR_THRE | LSR_TEMT) == LSR_THRE  # 0x43 is still being sent
    await wait_lsr(bus, LSR_TEMT)


@cocotb.test()
async def transmit_full_fifo(dut):
    """17 bytes fit: one being sent and 16 waiting. More are dropped."""
    bus, _, monitor = await setup(dut, div=1)
    data = [random.getrandbits(8) for _ in range(19)]

    async def collect():
        return [await monitor.receive() for _ in range(17)]

    received = cocotb.start_soon(collect())
    for byte in data:
        await bus.write(THR, byte)
    assert await received == data[:17]
    await wait_lsr(bus, LSR_TEMT)


@cocotb.test()
async def loopback_and_break(dut):
    bus, driver, _ = await setup(dut, div=1)
    await bus.write(MCR, 0x1F)
    assert await bus.read(MSR) == 0xF0
    await bus.write(THR, 0xC5)
    await wait_lsr(bus, LSR_DR)
    assert await bus.read(RBR) == 0xC5
    assert int(dut.tx_o.value) == 1
    await bus.write(MCR, 0)
    await bus.write(LCR, 0x43)
    await ClockCycles(dut.clk_i, 1)
    assert int(dut.tx_o.value) == 0
    await bus.write(LCR, 0x03)
    await ClockCycles(dut.clk_i, 1)
    assert int(dut.tx_o.value) == 1


@cocotb.test()
async def register_map(dut):
    dut.rx_i.value = 1
    await check_registers(dut, "uart")
