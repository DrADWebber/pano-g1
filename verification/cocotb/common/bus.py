# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Minimal APB4 and AHB-Lite managers for the packed-struct buses in pano_soc_pkg."""

import dataclasses

from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer


@dataclasses.dataclass
class Response:
    data: int
    error: bool


class ApbManager:
    """Drives an apb_req_t port and reads an apb_rsp_t port."""

    def __init__(self, clk, req, rsp):
        self._clk, self._req, self._rsp = clk, req, rsp
        self._drive(0, 0)

    def _drive(self, sel, enable, write=0, strb=0, addr=0, data=0):
        # Field order of apb_req_t: psel, penable, pwrite, pstrb, paddr, pwdata
        self._req.value = (sel << 70 | enable << 69 | write << 68 | strb << 64 | addr << 32 | data)

    async def access(self, write, addr, data=0, strb=0xF):
        strb = strb if write else 0
        await FallingEdge(self._clk)
        self._drive(1, 0, write, strb, addr, data)
        await FallingEdge(self._clk)
        self._drive(1, 1, write, strb, addr, data)
        while True:
            await ReadOnly()
            rsp = int(self._rsp.value)
            await FallingEdge(self._clk)
            if rsp >> 33:
                break
        self._drive(0, 0)
        return Response(rsp & 0xFFFFFFFF, bool(rsp >> 32 & 1))

    async def write(self, addr, data, strb=0xF):
        return await self.access(1, addr, data, strb)

    async def read(self, addr):
        return (await self.access(0, addr)).data


class AhbManager:
    """Pipelined AHB-Lite manager. run() takes a list of transfers and overlaps them as a CPU does."""

    def __init__(self, clk, req, rsp):
        self._clk, self._req, self._rsp = clk, req, rsp
        self._drive(None, 0)

    def _drive(self, item, wdata):
        # Field order of ahb_req_t: addr, write, trans, size, wdata
        if item is None:
            self._req.value = wdata
        else:
            write, addr, size, _ = item
            self._req.value = addr << 38 | write << 37 | 2 << 35 | size << 32 | wdata

    async def run(self, items):
        """Each item is (write, addr, size, data), or None for an idle cycle."""
        results = []
        queue = list(items)
        data_phase = None
        await FallingEdge(self._clk)
        while queue or data_phase is not None:
            addr_phase = queue[0] if queue else None
            wdata = data_phase[3] if data_phase is not None and data_phase[0] else 0
            self._drive(addr_phase, wdata)
            await ReadOnly()
            rsp = int(self._rsp.value)
            ready, error, rdata = rsp >> 33 & 1, rsp >> 32 & 1, rsp & 0xFFFFFFFF
            await FallingEdge(self._clk)
            if ready:
                if data_phase is not None:
                    results.append(Response(rdata, bool(error)))
                if queue:
                    data_phase = queue.pop(0)
                else:
                    data_phase = None
        self._drive(None, 0)
        return results


async def reset(dut, clk, rst):
    # Asynchronous resets need a falling edge. Make it before the first clock edge, because registers
    # hold random values until then. The tests start the clock low for the same reason.
    rst.value = 1
    await Timer(1, "ns")
    rst.value = 0
    for _ in range(5):
        await RisingEdge(clk)
    await FallingEdge(clk)
    rst.value = 1
    await RisingEdge(clk)
