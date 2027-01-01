# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The loader's network code: DHCP, ARP, ping and UDP, including hostile input."""

import random
import socket
import struct
import unittest

import g1
import tnp
from g1 import BROADCAST, DISCOVER, G1, G1_IP, HOST_IP, HOST_MAC, REQUEST, Udp, ip_frame, udp_frame

MAC = bytes.fromhex(g1.MAC.replace(":", ""))
HELLO = tnp.pack_header(tnp.DGRAM, 1, 0) + tnp.pack_message(tnp.CFG_READ, tnp.CFG_BOARD_ID, 7)
HOST = (HOST_IP, 5000)


def arp(target, op=1):
    return (BROADCAST + HOST_MAC + b"\x08\x06" + struct.pack(">HHBBH", 1, 0x0800, 6, 4, op) + HOST_MAC
            + socket.inet_aton(HOST_IP) + bytes(6) + socket.inet_aton(target))


def ping(size, dst=G1_IP, bad=False):
    body = bytes([8, 0, 0, 0]) + random.randbytes(4 + size)
    body = body[:2] + struct.pack(">H", g1.checksum(body) ^ bad) + body[4:]
    return ip_frame(body, 1, HOST_IP, dst, MAC), body


def is_ping(frame):
    return len(frame) > 42 and frame[12:14] == b"\x08\x00" and frame[23] == 1


def is_arp(frame):
    return frame[12:14] == b"\x08\x06"


def is_answer(frame):
    return g1.is_udp(frame) and Udp(frame).src[1] == 8321


class NetTest(unittest.TestCase):
    def start(self, **options):
        box = G1(g1.flash_contents(), button=True, **options)
        self.addCleanup(box.close)
        return box

    def alive(self, box, ip=G1_IP):
        frame, body = ping(20, ip)
        reply = box.ask(frame, lambda f: is_ping(f) and f[38:62] == body[4:])
        self.assertEqual(g1.checksum(reply[34:62]), 0)

    def silent(self, box, frames, wanted):
        """None of the frames may be answered. The final ping shows that they were all handled."""
        for frame in frames:
            box.send(frame)
            self.alive(box)
        self.assertFalse([f for f in box.frames if wanted(f)])

    def test_dhcp_and_arp(self):
        box = self.start()
        box.ready()
        self.assertEqual([kind for kind, _ in box.seen_dhcp], [DISCOVER, REQUEST])
        for _, message in box.seen_dhcp:
            self.assertEqual(message[28:34], MAC)
            self.assertIn(b"\x0c\x07pano-g1", message)
        announce = box.receive(is_arp)
        self.assertEqual(announce[:12], BROADCAST + MAC)
        self.assertEqual(announce[28:32], announce[38:42])
        box.send(arp(G1_IP))
        reply = box.receive(is_arp)
        self.assertEqual(reply[:42], HOST_MAC + MAC + b"\x08\x06" + bytes.fromhex("0001080006040002")
                         + MAC + socket.inet_aton(G1_IP) + HOST_MAC + socket.inet_aton(HOST_IP))
        self.silent(box, [arp("10.0.0.3"), arp(G1_IP, op=2), arp(G1_IP)[:30]], is_arp)

    def test_ping(self):
        box = self.start()
        box.ready()
        for size in (0, 1, 2, 3, 18, 55, 56, 300, 539, 540):
            frame, body = ping(size)
            box.send(frame)
            reply = box.receive(is_ping)[:len(frame)]
            self.assertEqual(reply[:12], HOST_MAC + MAC)
            self.assertEqual(reply[26:34], socket.inet_aton(G1_IP) + socket.inet_aton(HOST_IP))
            self.assertEqual(g1.checksum(reply[14:34]), 0)
            self.assertEqual(g1.checksum(reply[34:]), 0)
            self.assertEqual((reply[34], reply[38:]), (0, body[4:]))
        for frame in (ping(20, bad=True)[0], ping(20, "10.0.0.3")[0], ping(1000)[0]):
            box.send(frame)
        self.alive(box)
        self.assertFalse([f for f in box.frames if is_ping(f)])

    def test_udp_checks(self):
        box = self.start()
        box.ready()
        to = (G1_IP, 8321)
        for frame in (udp_frame(HELLO, HOST, to, MAC), udp_frame(HELLO, HOST, to, MAC, no_checksum=True),
                      udp_frame(HELLO, HOST, ("255.255.255.255", 8321), BROADCAST)):
            box.send(frame)
            answer = Udp(box.receive(is_answer))
            self.assertEqual((answer.dst_mac, answer.dst, answer.src), (HOST_MAC, HOST, to))
            messages = tnp.unpack_messages(tnp.unpack_header(answer.payload)[3])
            self.assertEqual(messages, [(tnp.CFG_READ_RESP, 0, 7, 0x00050000)])
        good = udp_frame(HELLO, HOST, to, MAC)
        self.silent(box, [
            udp_frame(HELLO, HOST, to, MAC, bad_udp=True),
            udp_frame(HELLO, HOST, to, MAC, bad_ip=True),
            udp_frame(HELLO, HOST, to, MAC, fragment=0x2000),
            udp_frame(HELLO, HOST, to, MAC, fragment=0x0001),
            udp_frame(HELLO, HOST, to, MAC, proto=6),
            udp_frame(HELLO, HOST, (G1_IP, 8320), MAC),
            udp_frame(HELLO, HOST, ("10.0.0.3", 8321), MAC),
            good[:14] + b"\x46" + good[15:],
            good[:38] + b"\xff\xff" + good[40:],        # UDP length beyond the packet
            good[:38] + b"\x00\x04" + good[40:],        # and shorter than its header
        ], is_answer)

    def test_hostile_frames(self):
        box = self.start()
        box.ready()
        rng = random.Random(5)
        good = [udp_frame(HELLO, HOST, (G1_IP, 8321), MAC), arp(G1_IP), ping(64)[0],
                udp_frame(bytes(240) + b"\x35\x01\x05", (HOST_IP, 67), (G1_IP, 68), MAC)]
        for i in range(400):
            if i % 4 == 0:
                body = rng.randbytes(rng.randrange(1500))
                if i % 8:                      # valid down to the UDP payload
                    frame = udp_frame(body[:1400], (HOST_IP, 67 if i % 16 == 4 else 9), (
                        G1_IP, 68 if i % 16 == 4 else 8321), MAC)
                else:
                    frame = MAC + HOST_MAC + rng.choice([b"\x08\x00", b"\x08\x06", b"\x86\xdd"]) + body
            else:
                frame = bytearray(rng.choice(good))
                for _ in range(rng.randrange(1, 4)):
                    frame[rng.randrange(12, len(frame))] = rng.randrange(256)
            box.send(bytes(frame[:1514]))
            if i % 2:
                self.alive(box)
        self.assertNotIn("watchdog", box.serial)

    def test_dhcp_refuses_bad_answers(self):
        box = self.start(dhcp=False)
        discover = Udp(box.receive(lambda f: g1.is_udp(f) and Udp(f).dst[1] == 67)).payload
        other = bytearray(discover)
        other[28] ^= 2
        box.dhcp_reply(discover, g1.OFFER, xid=b"\1\2\3\4")
        box.dhcp_reply(bytes(other), g1.OFFER)
        box.dhcp_reply(discover, g1.OFFER, server=False)
        box.dhcp_reply(discover, g1.OFFER, ip="0.0.0.0")
        box.dhcp_reply(discover, g1.ACK)
        again = Udp(box.receive(lambda f: g1.is_udp(f) and Udp(f).dst[1] == 67)).payload
        self.assertEqual(again[242], DISCOVER)
        box.dhcp_reply(discover, g1.OFFER)
        request = Udp(box.receive(lambda f: g1.is_udp(f) and Udp(f).payload[242] == REQUEST)).payload
        box.dhcp_reply(request, g1.NAK)
        box.receive(lambda f: g1.is_udp(f) and Udp(f).payload[242] == DISCOVER)
        self.assertNotIn("address", box.serial)
        box.dhcp = True
        box.ready()

    def test_link_local_address(self):
        """Without a DHCP server the loader picks its own address, but keeps asking."""
        box = self.start(dhcp=False)
        own = f"169.254.{MAC[4] % 254 + 1}.{MAC[5]}"
        box.ready(own)
        self.alive(box, own)
        box.dhcp = True
        box.ready()
        self.alive(box)

    def test_renewal_and_new_link(self):
        box = self.start(lease=20)
        box.ready()
        for _ in range(3):
            count = len(box.seen_dhcp)
            box._wait(lambda: len(box.seen_dhcp) > count or None, "renewal", 60)
            self.assertEqual(box.seen_dhcp[-1][0], REQUEST)
        self.assertNotIn("address", box.serial)      # it did not change
        box.lease = 3600
        count = len(box.seen_dhcp)
        box.replug()
        box._wait(lambda: DISCOVER in [k for k, _ in box.seen_dhcp[count:]] or None, "DHCP", 60)
        self.alive(box)

    def test_phy(self):
        """The PHY can be at any address. If it does not answer, the loader uses the network anyway."""
        for address in (0, 31, 99):
            box = self.start(phy=address)
            if address == 99:
                box.expect("no phy")
            box.ready()
            self.alive(box)
            box.close()
