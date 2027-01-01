# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Interrupted writes. The G1 must stay reachable, and the write must be possible to finish."""

import threading
import time

import engine
import g1
import make_image
import test_g1flash
from flash_case import SMALL_SECTOR, TIMING, FlashCase, overlay
from g1 import BUILD

OLD = g1.flash_contents(bitstream=test_g1flash.make_bitstream(1, words=1500))
NEW_BITS = test_g1flash.make_bitstream(2, words=1500)
HELLO = make_image.zephyr_image((BUILD / "zephyr/hello/zephyr/zephyr.bin").read_bytes())


class RepairTest(FlashCase):
    def test_network_fails_while_writing(self):
        """The cable comes out while the bitstream is half written."""
        box = self.start(OLD, button=False)
        bits = self.file("new.bit", NEW_BITS)
        store = self.folder / "store" / g1.MAC.replace(":", "") / "pending.bin"

        def cut():
            while not store.exists():
                time.sleep(0.01)
            box.packets_left = 1500

        threading.Thread(target=cut, daemon=True).start()
        text = self.tool(box, "write", "--bitstream", bits, expect=3)
        self.assertIn("DO NOT POWER OFF", text)
        self.assertNotIn("starting", box.serial)
        box.packets_left = None
        self.assertIn("did not finish", self.tool(box, "write", "--bitstream", bits, expect=1))
        self.assertIn("Success", self.tool(box, "resume"))
        self.assertSameFlash(self.flash_after_power_off(box), overlay(OLD, (0, NEW_BITS)))

    def write_program(self, box, stop_after=None):
        """Writes the program at its real place, as g1flash does. May cut the power on the way."""
        padded = HELLO + b"\xff" * (-len(HELLO) % SMALL_SECTOR)
        first = make_image.IMAGE_OFFSET // SMALL_SECTOR
        with engine.Device("127.0.0.1", box.port, TIMING, attempts=2) as device:
            for i in range(len(padded) // SMALL_SECTOR):
                data = padded[i * SMALL_SECTOR:(i + 1) * SMALL_SECTOR]
                if i == stop_after:
                    device.lock(False)
                    device._open().start_erase((first + i) * SMALL_SECTOR // 4)
                    return
                device.write_sector(first + i, data, lambda text: None)

    def test_power_fails_while_writing_zephyr(self):
        box = self.start(overlay(OLD, (make_image.IMAGE_OFFSET, HELLO)))
        for sector in (0, 2):
            self.write_program(box, stop_after=sector)
            box.power_off()                     # in the middle of the erase
            self.assertNotEqual(box.flash, OLD)
            box.power_on()
            box.expect("no image" if sector == 0 else "image is damaged")
            box.ready()
        self.write_program(box)
        self.assertSameFlash(self.flash_after_power_off(box),
                             overlay(OLD, (make_image.IMAGE_OFFSET, HELLO)))
        box.power_on()
        box.expect("Hello World! pano_g1")
