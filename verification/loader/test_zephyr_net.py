# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Zephyr's network stack on our Ethernet driver, started by the loader on the whole chip."""

import pathlib
import random
import socket
import struct
import sys
import unittest

import g1
from g1 import BUILD, G1, G1_IP, HOST_IP, HOST_MAC, Udp, checksum, flash_contents, ip_frame, udp_frame
from test_net import MAC, arp, is_arp, is_ping, ping

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "scripts/verification"))
from check_terminal import read_picture, text_of  # noqa: E402

PROGRAM = (BUILD / "zephyr/net/zephyr/zephyr.bin")
FIN, SYN, PSH, ACK = 1, 2, 8, 16


def is_tcp(frame):
    return len(frame) >= 54 and frame[12:14] == b"\x08\x00" and frame[23] == 6


class Tcp:
    """A segment from the G1. The checksum is checked."""

    def __init__(self, frame):
        ip = frame[14:]
        segment = ip[20:struct.unpack(">H", ip[2:4])[0]]
        assert checksum(ip[12:20] + struct.pack(">HH", 6, len(segment)) + segment) == 0, "bad TCP checksum"
        self.sport, self.dport, self.seq, self.ack, offset, self.flags = struct.unpack(">HHIIBB", segment[:14])
        self.data = segment[(offset >> 4) * 4:]


def tcp_frame(port, seq, ack, flags, data=b""):
    segment = struct.pack(">HHIIBBHHH", port, 7, seq % (1 << 32), ack % (1 << 32), 0x50, flags, 8192, 0, 0) + data
    addresses = socket.inet_aton(HOST_IP) + socket.inet_aton(G1_IP)
    total = checksum(addresses + struct.pack(">HH", 6, len(segment)) + segment)
    return ip_frame(segment[:16] + struct.pack(">H", total) + segment[18:], 6, HOST_IP, G1_IP, MAC)


class ZephyrNetTest(unittest.TestCase):
    def start(self, **options):
        box = G1(flash_contents(PROGRAM.read_bytes()), fast=True, **options)
        self.addCleanup(box.close)
        box.expect("starting\r\n", 240)
        box.expect(f"net: address {G1_IP}", 240)
        box.send(arp(G1_IP))        # tells the G1 who we are, too
        reply = box.receive(lambda f: is_arp(f) and f[20:22] == b"\x00\x02")
        self.assertEqual(reply[:12], HOST_MAC + MAC)
        return box

    def echo(self, box, data, port=5000, clocks=0):
        frame = udp_frame(data, (HOST_IP, port), (G1_IP, 7), MAC)
        box.ask(frame, lambda f: g1.is_udp(f) and Udp(f).dst == (HOST_IP, port) and Udp(f).payload == data,
                clocks)

    def test_ping_and_udp(self):
        box = self.start()
        for size in (0, 1, 2, 3, 17, 18, 19, 20, 100, 255, 1023, 1470, 1471, 1472):
            with self.subTest(size):
                self.echo(box, random.randbytes(size))
                frame, body = ping(max(size - 4, 0))
                reply = box.ask(frame, lambda f, b=body: is_ping(f) and f[38:34 + len(b)] == b[4:])
                self.assertEqual(checksum(reply[34:34 + len(body)]), 0)

    def test_checksums(self):
        """Frames with a wrong checksum get no answer. Padding does not count, whatever it is."""
        box = self.start()
        self.echo(box, b"hello")
        for size in (1, 2, 5, 18, 101, 1472):
            data = random.randbytes(size)
            good = udp_frame(data, (HOST_IP, 5002), (G1_IP, 7), MAC)
            end = 14 + 20 + 8 + size

            def answer(f, d=data):
                return g1.is_udp(f) and Udp(f).dst[1] == 5002 and Udp(f).payload == d

            with self.subTest(size):
                for at in (24, 40, end - 1):
                    bad = bytearray(good)
                    bad[at] ^= 1 << random.randrange(8)
                    box.send(bytes(bad))
                self.echo(box, b"after the bad ones " + bytes([size & 255]))
                with box.lock:
                    self.assertFalse([f for f in box.frames if g1.is_udp(f) and Udp(f).dst[1] == 5002])
                box.ask(good[:end] + random.randbytes(max(60 - end, 0)), answer)
                with box.lock:
                    box.frames.clear()
                box.ask(good[:40] + bytes(2) + good[42:], answer)       # no checksum
                quiet = box.cycles() + 400_000
                while box.cycles() < quiet:
                    pass
                with box.lock:
                    box.frames.clear()

    def test_bursts(self):
        """Frames as fast as the wire allows. Some may be lost, but none damaged, and all is well after."""
        box = self.start()
        for _ in range(10):
            # Copies of the last question may still be on their way, and would fill the MAC's buffers.
            quiet = box.cycles() + 1_000_000
            while box.cycles() < quiet:
                pass
            with box.lock:
                box.frames.clear()
            data = [bytes([i]) * random.choice((18, 200, 1472)) for i in range(12)]
            for item in data:
                box.send(udp_frame(item, (HOST_IP, 5001), (G1_IP, 7), MAC))
            first = box.receive(lambda f: g1.is_udp(f) and Udp(f).dst[1] == 5001)
            self.assertIn(Udp(first).payload, data)
            self.echo(box, b"still there")
            with box.lock:
                answers = [Udp(f).payload for f in box.frames if g1.is_udp(f) and Udp(f).dst[1] == 5001]
            for answer in answers:
                self.assertIn(answer, data)

    def test_monitor(self):
        """The monitor scrolls all the time while frames come and go. Both use the copy engine."""
        box = self.start(picture=True)

        def show(text):
            box.send(udp_frame(text.encode(), (HOST_IP, 5003), (G1_IP, 8), MAC))

        show("\n" * 30)         # from now on, each line scrolls
        self.echo(box, b"ready", clocks=2_000_000)      # The MAC has room for only two frames.
        for i in range(20):
            # A few lines for each update, or the terminal would draw a new screen instead of scrolling.
            end = box.cycles() + 850_000
            show("".join(f"message {i} line {j}\n" for j in range(random.randrange(1, 4))))
            # Zephyr answers pings while the terminal draws, so some arrive in the middle of a copy.
            while box.cycles() < end:
                frame, body = ping(random.choice((18, 700, 1400)))
                box.ask(frame, lambda f, b=body: is_ping(f) and f[38:34 + len(b)] == b[4:], clocks=2_000_000)
            # The echo thread has to wait for the terminal, so this comes last.
            self.echo(box, random.randbytes(random.choice((18, 700, 1471, 1472))), clocks=2_000_000)
        lines = [f"{i:2} " + "".join(random.choices("abcdefgh 0123456789", k=43)).rstrip() for i in range(29)]
        # There were never more than two frames at once, so none may be lost.
        self.assertEqual(box.repeated, 0)
        for _ in range(3):              # in case one is lost
            show("\x1b[H\x1b[2J" + "\n".join(lines))
            self.echo(box, random.randbytes(1472), clocks=2_000_000)
        quiet = box.cycles() + 4_000_000        # The screen has to catch up.
        while box.cycles() < quiet:
            pass
        box.power_off()
        self.assertEqual(text_of(read_picture(box.picture_file)), [*lines, ""])

    def test_tcp(self):
        box = self.start()
        port, seq = 40000, 1000

        def from_g1(frame):
            return is_tcp(frame) and Tcp(frame).dport == port

        answer = Tcp(box.ask(tcp_frame(port, seq, 0, SYN),
                             lambda f: from_g1(f) and Tcp(f).flags & (SYN | ACK) == SYN | ACK))
        seq, theirs = seq + 1, answer.seq + 1
        self.assertEqual(answer.ack, seq)
        box.send(tcp_frame(port, seq, theirs, ACK))
        for size in (1, 7, 536, 1200, 1, 1201, 333):
            data, back = random.randbytes(size), b""
            frame = tcp_frame(port, seq, theirs, ACK | PSH, data)
            for _ in range(100):
                if len(back) == size:
                    break
                box.send(frame)
                try:
                    segment = Tcp(box.receive(lambda f, s=theirs: from_g1(f) and Tcp(f).data
                                              and Tcp(f).seq == s, 1))
                except AssertionError:
                    continue
                back, theirs = back + segment.data, theirs + len(segment.data)
                frame = tcp_frame(port, seq + size, theirs, ACK)
            self.assertEqual(back, data)
            seq += size
        box.ask(tcp_frame(port, seq, theirs, FIN | ACK), lambda f: from_g1(f) and Tcp(f).flags & FIN)

    def test_cable(self):
        """Zephyr notices the cable, and carries on when it is back."""
        box = self.start()
        for _ in range(2):
            box.command("link0")
            box.expect("net: link down", 240)
            box.command("link1")
            box.expect("net: link up", 240)
            box.expect(f"net: address {G1_IP}", 240)
            self.echo(box, b"back again")
