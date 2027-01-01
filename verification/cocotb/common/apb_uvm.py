# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""pyuvm agent for one APB port. Its monitor marks each access with the agent's name."""

import cocotb
from cocotb.triggers import RisingEdge
from pyuvm import (
    uvm_agent,
    uvm_analysis_port,
    uvm_component,
    uvm_driver,
    uvm_sequence,
    uvm_sequence_item,
    uvm_sequencer,
)

from common.bus import ApbManager


class ApbItem(uvm_sequence_item):
    def __init__(self, name="apb_item", write=False, addr=0, data=0, port=""):
        super().__init__(name)
        self.write, self.addr, self.data, self.port = write, addr, data, port


class ApbDriver(uvm_driver):
    async def run_phase(self):
        agent = self.get_parent()
        bus = ApbManager(cocotb.top.clk_i, agent.req, agent.rsp)
        while True:
            item = await self.seq_item_port.get_next_item()
            if item.write:
                await bus.write(item.addr, item.data)
            else:
                item.data = await bus.read(item.addr)
            self.seq_item_port.item_done()


class ApbMonitor(uvm_component):
    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)

    async def run_phase(self):
        dut, agent = cocotb.top, self.get_parent()
        await RisingEdge(dut.rst_ni)
        while True:
            # Sleep while the bus is idle. Waking on every clock makes the simulation far slower.
            if not int(agent.req.value) >> 70:
                await agent.req.value_change
            await RisingEdge(dut.clk_i)
            req = int(agent.req.value)
            if req >> 69 & 3 == 3:
                write = bool(req >> 68 & 1)
                data = req if write else int(agent.rsp.value)
                self.ap.write(ApbItem("seen", write, req >> 32 & 0xFFF, data & 0xFFFFFFFF,
                                      agent.get_name()))


class ApbAgent(uvm_agent):
    def __init__(self, name, parent, req, rsp):
        super().__init__(name, parent)
        self.req, self.rsp = req, rsp

    def build_phase(self):
        self.sequencer = uvm_sequencer("sequencer", self)
        self.driver = ApbDriver("driver", self)
        self.monitor = ApbMonitor("monitor", self)

    def connect_phase(self):
        self.driver.seq_item_port.connect(self.sequencer.seq_item_export)


class RegisterSequence(uvm_sequence):
    """Adds register access helpers with the same interface as ApbManager."""

    async def write(self, addr, data):
        item = ApbItem("write", True, addr, data)
        await self.start_item(item)
        await self.finish_item(item)

    async def read(self, addr):
        item = ApbItem("read", False, addr)
        await self.start_item(item)
        await self.finish_item(item)
        return item.data
