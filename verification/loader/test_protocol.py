# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The loader's side of the Pano flash protocol, packet by packet."""

import socket
import time
import unittest

import g1
import tnp
from g1 import G1

SCRATCH = 0x80000 // 4


class Client:
    """Sends single packets, with none of the retries in tnp.Session."""

    def __init__(self, box):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.address = ("127.0.0.1", box.port)

    def send(self, flags, seq, payload=b"", ack=100):
        self.sock.sendto(tnp.pack_header(flags, seq, ack) + payload, self.address)

    def receive(self, timeout=10.0):
        self.sock.settimeout(timeout)
        try:
            flags, seq, ack, payload = tnp.unpack_header(self.sock.recv(2048))
        except TimeoutError:
            return None
        return flags, seq, ack, tnp.unpack_messages(payload)

    def ask(self, *args, **kwargs):
        self.send(*args, **kwargs)
        return self.receive()

    def connect(self):
        assert self.ask(tnp.SYN, 0) == (tnp.SYN | tnp.ACK, 100, 0, [])


def message(op, addr, value=None, tid=1):
    return tnp.pack_message(op, addr, tid, value)


def write(addr, value):
    return message(tnp.MEM_WRITE, addr, value)


READ_WORD = write(tnp.REG_SPI_ADDR, SCRATCH) + message(tnp.MEM_READ, tnp.REG_SPI_DATA)


class ProtocolTest(unittest.TestCase):
    def setUp(self):
        self.box = G1(g1.flash_contents(), button=True)
        self.addCleanup(self.box.close)
        self.box.ready()
        self.client = Client(self.box)
        self.addCleanup(self.client.sock.close)

    def alive(self):
        """Shows that earlier packets have been handled, without an answer."""
        self.assertEqual(self.client.ask(tnp.DGRAM, 0, message(tnp.CFG_READ, 0))[0], tnp.DGRAM)

    def value(self, answer):
        self.assertEqual(len(answer[3]), 1, answer)
        return answer[3][0][3]

    def test_configuration(self):
        self.client.connect()
        payload = b"".join(message(tnp.CFG_READ, a, tid=t) for t, a in enumerate((0, 1, 0x10, 0x11, 9)))
        flags, seq, ack, messages = self.client.ask(tnp.ACK, 1, payload)
        self.assertEqual((flags, seq, ack), (tnp.ACK, 101, 1))
        self.assertEqual(messages, [(2, 0, 0, 0x00050000), (2, 1, 1, 0x01000001), (2, 0x10, 2, 0x001C),
                                    (2, 0x11, 3, 0x02AABBCC), (2, 9, 4, 0)])

    def test_repeats_get_the_same_reply(self):
        self.client.connect()
        first = self.client.ask(tnp.ACK, 1, READ_WORD)
        self.assertEqual(self.value(first), 0xFFFFFFFF)
        for _ in range(3):
            self.assertEqual(self.client.ask(tnp.ACK, 1, READ_WORD), first)
        # Sequence numbers that are neither the next nor the last are ignored.
        for seq in (0, 3, 0x800, 0xFFF):
            self.client.send(tnp.ACK, seq, READ_WORD)
            self.alive()
        self.assertEqual(self.client.ask(tnp.ACK, 2, READ_WORD)[:3], (tnp.ACK, 102, 2))

    def test_repeat_does_not_write_twice(self):
        self.client.connect()
        self.client.ask(tnp.ACK, 1, write(tnp.REG_SPI_UNLOCK, 1))
        program = write(tnp.REG_SPI_ADDR, SCRATCH) + write(tnp.REG_SPI_DATA, 0xFFFF0000)
        self.client.ask(tnp.ACK, 2, program)
        self.client.ask(tnp.ACK, 3, write(tnp.REG_SPI_ADDR, SCRATCH + 1))
        self.client.send(tnp.ACK, 2, program)
        words = [write(tnp.REG_SPI_ADDR, SCRATCH + i) + message(tnp.MEM_READ, tnp.REG_SPI_DATA)
                 for i in (0, 1)]
        answer = self.client.ask(tnp.ACK, 4, b"".join(words))
        self.assertEqual([m[3] for m in answer[3]], [0xFFFF0000, 0xFFFFFFFF])

    def test_sequence_numbers_wrap(self):
        self.client.connect()
        self.assertEqual(self.client.ask(tnp.SYN, 0xFFE)[:3], (tnp.SYN | tnp.ACK, 100, 0xFFE))
        for seq in (0xFFF, 0, 1):
            self.assertEqual(self.client.ask(tnp.ACK, seq, READ_WORD)[2], seq)

    def test_locked_flash_is_not_changed(self):
        self.client.connect()
        change = (write(tnp.REG_SPI_ADDR, 0) + write(tnp.REG_SPI_DATA, 0) + write(tnp.REG_SPI_ERASE, 0))
        self.client.ask(tnp.ACK, 1, change)
        self.client.ask(tnp.ACK, 2, write(tnp.REG_SPI_UNLOCK, 1))
        self.client.ask(tnp.ACK, 3, write(tnp.REG_SPI_UNLOCK, 0))
        self.client.ask(tnp.ACK, 4, change)
        # A new session starts locked.
        self.client.ask(tnp.ACK, 5, write(tnp.REG_SPI_UNLOCK, 1))
        self.client.connect()
        self.client.ask(tnp.ACK, 1, change)
        self.assertIsNotNone(self.client.ask(tnp.ACK, 2, READ_WORD))
        self.box.power_off()
        self.assertEqual(self.box.flash, g1.flash_contents())

    def test_other_hosts(self):
        self.client.connect()
        other = Client(self.box)
        self.addCleanup(other.sock.close)
        self.assertEqual(other.ask(tnp.ACK, 1, READ_WORD)[0], tnp.RST)
        other.send(tnp.RST, 0)                                      # must not end our session
        self.assertEqual(self.client.ask(tnp.ACK, 1, READ_WORD)[2], 1)
        other.connect()                                             # a new session replaces it
        self.assertEqual(self.client.ask(tnp.ACK, 2, READ_WORD)[0], tnp.RST)
        self.assertEqual(other.ask(tnp.ACK, 1, READ_WORD)[2], 1)
        other.send(tnp.RST, 0)
        self.assertEqual(other.ask(tnp.ACK, 2, READ_WORD)[0], tnp.RST)

    def test_quiet_during_erase(self):
        """Flash requests go unanswered until an erase ends, so nobody reads false data."""
        self.client.connect()
        self.client.ask(tnp.ACK, 1, write(tnp.REG_SPI_UNLOCK, 1))
        self.client.ask(tnp.ACK, 2, write(tnp.REG_SPI_ADDR, SCRATCH) + write(tnp.REG_SPI_DATA, 0))
        self.assertEqual(self.value(self.client.ask(tnp.ACK, 3, READ_WORD)), 0)
        self.assertIsNotNone(self.client.ask(tnp.ACK, 4, write(tnp.REG_SPI_ERASE, 0)))
        tries, answer = 0, None
        self.client.send(tnp.ACK, 5, READ_WORD)
        answer = self.client.receive(0.05)
        self.assertIsNone(answer)
        self.client.send(tnp.DGRAM, 0, message(tnp.CFG_READ, 0))   # everything else still works
        self.assertEqual(self.client.receive()[0], tnp.DGRAM)
        end = time.monotonic() + 30
        while answer is None and time.monotonic() < end:
            tries += 1
            self.client.send(tnp.ACK, 5, READ_WORD)
            answer = self.client.receive(0.05)
        self.assertEqual(self.value(answer), 0xFFFFFFFF)

    def test_odd_packets(self):
        self.client.connect()
        long = b"".join(message(tnp.CFG_READ, 0, tid=t) for t in range(150))
        skipped = (b"\x08\x06" + bytes(6)                            # another endpoint
                   + b"\x00\x03" + bytes(3)                          # too short
                   + message(9, 5) + message(tnp.MEM_WRITE, tnp.REG_SPI_UNLOCK)   # no value
                   + message(tnp.MEM_READ, 0x1234))
        answer = self.client.ask(tnp.ACK, 1, skipped)
        self.assertEqual(answer[3], [(5, 0x1234, 1, 0xFFFFFFFF)])
        self.assertEqual(len(self.client.ask(tnp.ACK, 2, long[:1400])[3]), 100)     # the reply is full
        self.assertEqual(self.client.ask(tnp.ACK, 3, READ_WORD[:-1])[3], [])
        for junk in (b"\x02" + bytes(20), b"\x01\x40", b""):
            self.client.sock.sendto(junk, self.client.address)
            self.alive()
        self.assertEqual(self.client.ask(tnp.ACK, 4, READ_WORD)[2], 4)
