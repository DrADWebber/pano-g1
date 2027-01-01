# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""When the loader starts Zephyr, and when it must not."""

import time
import unittest

import g1
import make_image
import tnp
from g1 import BUILD, G1, flash_contents

HELLO = (BUILD / "zephyr/hello/zephyr/zephyr.bin").read_bytes()
BOARD = (BUILD / "zephyr/board/zephyr/zephyr.bin").read_bytes()
IMAGE = make_image.IMAGE_OFFSET

# lui a0, 0x40000; li a1, '!'; sw a1, 0(a0); j .
HANG = b"".join(w.to_bytes(4, "little") for w in (0x40000537, 0x02100593, 0x00B52023, 0x0000006F))
# lui t0, 0x90000; jr t0, where there is no memory
CRASH = b"".join(w.to_bytes(4, "little") for w in (0x900002B7, 0x00028067))


class BootTest(unittest.TestCase):
    def start(self, flash, **options):
        box = G1(flash, **options)
        self.addCleanup(box.close)
        return box

    def reachable(self, box):
        session = tnp.Session("127.0.0.1", box.port, 5)
        self.addCleanup(session.sock.close)
        self.assertEqual(session.read_config(tnp.CFG_MAC_LO), [0x02AABBCC])
        return session

    def stays(self, box):
        """The loader must still be there after its 5 second window. Four lease renewals take 40."""
        box.lease = 20
        count = len(box.seen_dhcp)
        box.replug()
        box._wait(lambda: len(box.seen_dhcp) >= count + 6 or None, "renewals", 120)
        self.assertNotIn("starting", box.serial)

    def test_starts_zephyr(self):
        box = self.start(flash_contents(HELLO))
        self.assertIn("mac 001c02aabbcc", box.expect("image ok\r\n"))
        box.ready()
        box.expect("starting\r\n")
        box.expect("Hello World! pano_g1")

    def test_starts_without_network(self):
        for options in (dict(link=False), dict(dhcp=False)):
            with self.subTest(options):
                box = self.start(flash_contents(HELLO), **options)
                box.expect("Hello World! pano_g1")

    def test_button_keeps_loader(self):
        box = self.start(flash_contents(HELLO), button=True, fast=True)
        box.ready()
        self.stays(box)
        self.reachable(box)

    def test_session_keeps_loader(self):
        box = self.start(flash_contents(HELLO), fast=True)
        box.ready()
        self.reachable(box).close()
        self.stays(box)

    def test_missing_or_damaged_image(self):
        good = flash_contents(HELLO)

        def changed(offset, data):
            return good[:IMAGE + offset] + data + good[IMAGE + offset + len(data):]

        cases = {
            "blank": (flash_contents(), "no image"),
            "magic": (changed(0, b"X"), "no image"),
            "size in header": (changed(4, b"\x01"), "no image"),
            "entry in header": (changed(8, b"\x04"), "no image"),
            "header check": (changed(16, bytes(4)), "no image"),
            "too large": (changed(0, make_image.with_crc(
                b"PG1Z" + (make_image.IMAGE_MAX + 1).to_bytes(4, "little") + bytes(8))), "no image"),
            "entry outside": (changed(0, make_image.with_crc(
                b"PG1Z" + (16).to_bytes(4, "little") * 2 + bytes(4))), "no image"),
            "first byte": (changed(256, bytes([HELLO[0] ^ 1])), "image is damaged"),
            "last byte": (changed(255 + len(HELLO), bytes([HELLO[-1] ^ 128])), "image is damaged"),
        }
        for name, (flash, message) in cases.items():
            with self.subTest(name):
                box = self.start(flash)
                box.expect(message)
                box.ready()
                self.reachable(box)
                self.assertNotIn("starting", box.serial)
                box.close()

    def test_largest_image(self):
        body = HANG + bytes(i * 7 & 0xFF for i in range(make_image.IMAGE_MAX - len(HANG)))
        self.start(flash_contents(body), fast=True).expect("starting\r\n!", 240)
        with self.assertRaises(ValueError):
            make_image.zephyr_image(body + b"x")

    def test_missing_identity(self):
        for mac in (None, g1.MAC):
            flash = bytearray(flash_contents(mac=mac))
            flash[make_image.IDENTITY_OFFSET + 5] ^= 1
            box = self.start(bytes(flash))
            box.expect("no identity in flash")
            box.expect("mac 0250414e4f47")
            box.ready()
            box.close()

    def test_crash_returns_to_loader(self):
        """A program that hangs is restarted by the watchdog, and the loader can be reached."""
        for program in (HANG, CRASH):
            box = self.start(flash_contents(program), fast=True)
            box.expect("starting\r\n")
            box.expect("restarted by the watchdog", 120)
            box.ready()
            self.reachable(box)
            box.close()

    def test_crash_loop_continues(self):
        """Without anybody to repair it, the program gets another chance after a longer wait."""
        box = self.start(flash_contents(HANG), fast=True)
        for _ in range(2):
            box.expect("starting\r\n!", 180)
            box.expect("restarted by the watchdog", 180)

    def test_flash_change_survives_reset(self):
        """After a write starts, only a power cycle lets Zephyr start again."""
        box = self.start(flash_contents(HELLO), fast=True)
        box.ready()
        session = self.reachable(box)
        session.write_register(tnp.REG_SPI_UNLOCK, 1)
        session.write_flash_word(0x80000 // 4, 0x12345678)
        box.command("reset")
        box.expect("image ok")
        box.ready()
        self.stays(box)
        box.power_off()
        box.power_on()
        box.expect("Hello World! pano_g1")

    def test_zephyr_drivers(self):
        """Zephyr's flash and watchdog drivers, a reboot and a hang. Both end up in the loader."""
        box = self.start(flash_contents(BOARD), fast=True)
        box.expect("run 1\r\nrebooting", 180)
        for run in ("run 2\r\nhanging", "run 3\r\nboard test passed"):
            box.expect("restarted by the watchdog", 180)
            box.expect(run, 180)

    def test_zephyr_stops_the_watchdog(self):
        """An ordinary program must not be reset after the loader's 21 seconds."""
        box = self.start(flash_contents(HELLO), fast=True)
        box.expect("Hello World! pano_g1")
        start = box.cycles()
        end = time.monotonic() + 120
        while box.cycles() - start < 6_000_000 and time.monotonic() < end:   # the limit is 4.2 million
            time.sleep(0.5)
        self.assertGreater(box.cycles() - start, 6_000_000)
        self.assertNotIn("loader", box.serial)
