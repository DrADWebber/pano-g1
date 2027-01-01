# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Compares a block's registers with docs/spec/pano_soc.rdl."""

import pathlib
import random

import cocotb
from cocotb.clock import Clock
from systemrdl import RDLCompiler

from common.bus import ApbManager, reset

RDL = pathlib.Path(__file__).resolve().parents[3] / "docs/spec/pano_soc.rdl"


def mask(field):
    return (1 << field.high + 1) - (1 << field.low)


# Nothing is at these offsets in any block, and bits 31:12 and 1:0 of an address have no meaning there.
UNUSED = 0xFC, 0xFFC
IGNORED = 0xFFFF_F003


async def check_registers(dut, block, *resets, limit=0x1000):
    """Resets the block and checks it. Its other inputs must already be set."""
    cocotb.start_soon(Clock(dut.clk_i, 40, "ns").start(start_high=False))
    bus = ApbManager(dut.clk_i, dut.apb_i, dut.apb_o)
    for signal in resets or (dut.rst_ni,):
        await reset(dut, dut.clk_i, signal)
    rdl = RDLCompiler()
    rdl.compile_file(str(RDL))
    registers = list(rdl.elaborate(block).top.registers())
    read = {r.address_offset: r for r in registers if r.has_sw_readable}

    for addr in UNUSED:
        assert addr not in {r.address_offset for r in registers}
        for value in (0xFFFF_FFFF, 0):
            assert not (await bus.write(addr, value)).error

    # Reset values, and zeros wherever nothing is defined
    for addr in range(0, limit, 4):
        known, want = 0xFFFFFFFF, 0
        for field in read[addr].fields() if addr in read else ():
            initial = field.get_property("reset")
            if initial is None:
                known &= ~mask(field)
            else:
                want |= initial << field.low
        for at in (addr, addr | IGNORED):
            rsp = await bus.access(0, at)
            assert not rsp.error, f"{block} {at:#x}: bus error"
            assert rsp.data & known == want, f"{block} {at:#x}: reset value {rsp.data:#x}, want {want:#x}"

    # Written values. Bits that software cannot write, or that need a 1 to clear, stay as they were.
    # The library gives None, and not the property's default, for a register that does not mention it.
    probed = [r for r in registers if r.get_property("probe", default=True) and r.has_sw_readable]
    assert probed, f"{block}: no register to write to"
    for reg in probed:
        addr = reg.address_offset
        writable = fixed = 0
        for field in reg.fields():
            if field.get_property("reset") is None:
                continue
            if field.is_sw_writable and not field.get_property("onwrite"):
                writable |= mask(field)
            else:
                fixed |= mask(field)
        before = await bus.read(addr)
        if reg.has_sw_writable:
            for value in (0xFFFFFFFF, 0, random.getrandbits(32), random.getrandbits(32)):
                await bus.write(addr, value)
                got = await bus.read(addr)
                assert (got ^ value) & writable == 0, f"{block} {addr:#x}: read {got:#x}, wrote {value:#x}"
                assert (got ^ before) & fixed == 0, f"{block} {addr:#x}: a read-only bit changed"
            await bus.write(addr, before & writable)
        else:
            await bus.write(addr, 0xFFFFFFFF)
            assert (await bus.read(addr) ^ before) & fixed == 0, f"{block} {addr:#x}: not read only"
