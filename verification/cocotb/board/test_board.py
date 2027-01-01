# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The loader and Zephyr on the whole FPGA design, through its pins."""

import socket
import struct

import cocotb
import packets as p
from cocotb.triggers import Timer, with_timeout
from common.ethernet import MiiSink, MiiSource
from common.serial import SerialMonitor

G1_MAC = bytes.fromhex("001c02aabbcc")


class Board:
    def __init__(self, dut):
        self.source = MiiSource(dut.eth_rxc_o, dut.mii_rx_i)
        self.sink = MiiSink(dut.eth_txc_o, dut.mii_tx_o)
        self.serial = SerialMonitor(dut.uart_tx_o, 1e9 / 115200)
        self.text = ""
        cocotb.start_soon(self._collect())

    async def _collect(self):
        await Timer(1, "us")        # pins are not driven until the clocks start
        cocotb.start_soon(self.sink.run())
        while True:
            self.text += chr(await self.serial.receive())

    async def expect(self, wanted, ms):
        async def poll():
            while wanted not in self.text:
                await Timer(20, "us")
        await with_timeout(poll(), ms, "ms")

    async def frame(self, wanted, ms=60):
        async def search():
            while True:
                got = await self.sink.frames.get()
                assert got.good, got
                if wanted(got.frame):
                    return got.frame
        return await with_timeout(search(), ms, "ms")

    async def dhcp(self, kind):
        frame = await self.frame(lambda f: p.is_udp(f) and p.Udp(f).dst[1] == 67, 400)
        message = p.Udp(frame).payload
        assert p.dhcp_kind(message) == kind and message[28:34] == G1_MAC
        return message


@cocotb.test()
async def network_then_zephyr(dut):
    board = Board(dut)
    await board.source.send(p.dhcp_answer(await board.dhcp(p.DISCOVER), p.OFFER))
    await board.source.send(p.dhcp_answer(await board.dhcp(p.REQUEST), p.ACK))
    await board.expect(f"address {p.G1_IP}", 20)

    ours, theirs = socket.inet_aton(p.HOST_IP), socket.inet_aton(p.G1_IP)
    arp = bytes.fromhex("0001080006040001")
    await board.source.send((p.BROADCAST + p.HOST_MAC + b"\x08\x06" + arp + p.HOST_MAC + ours
                             + bytes(6) + theirs).ljust(60, b"\0"))
    answer = await board.frame(lambda f: f[12:14] == b"\x08\x06" and f[21] == 2)
    assert answer[:6] == p.HOST_MAC and answer[22:32] == G1_MAC + theirs

    ping = struct.pack(">BBHHH", 8, 0, 0, 1, 2) + b"pano logic g1" * 20
    ping = ping[:2] + struct.pack(">H", p.checksum(ping)) + ping[4:]
    await board.source.send(p.ip_frame(ping, 1, p.HOST_IP, p.G1_IP, G1_MAC))
    answer = await board.frame(lambda f: f[23] == 1)
    assert answer[34] == 0 and answer[38:34 + len(ping)] == ping[4:]

    await board.expect("starting", 200)
    await board.expect("Hello World! pano_g1", 50)
