# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The first conversion of a G1 at its real flash size: backup, write everything, power cycle, boot.

This takes several minutes, because g1flash reads the whole 1 MB three times. One test writes a small bitstream with
the right layout. The other writes the one from "make ise", if there is one.
"""

import unittest

import g1
import make_image
import test_g1flash
from bitstream import strip_bit_header
from flash_case import FlashCase, overlay
from g1 import BUILD

REAL = BUILD / "ise/pano_g1_top.bit"
HELLO = (BUILD / "zephyr/hello/zephyr/zephyr.bin").read_bytes()


class FullTest(FlashCase):
    small = False

    def convert(self, bits):
        old = g1.flash_contents(mac=None)
        box = self.start(old)
        sectors = [*range((len(bits) + 0xFFFF) // 0x10000), 12, 15]
        image, identity = make_image.zephyr_image(HELLO), make_image.identity_image(g1.MAC)
        text = self.tool(box, "write", "--bitstream", self.file("new.bit", bits),
                         "--data", f"0xC0000:{self.file('zephyr.img', image)}",
                         "--data", f"0xF0000:{self.file('identity.img', identity)}")
        self.assertIn(f"{len(sectors)} of 16 sectors need writing: {', '.join(map(str, sectors))}", text)
        self.assertIn("Success", text)
        self.assertSameFlash(self.flash_after_power_off(box),
                             overlay(old, (0, bits), (0xC0000, image), (0xF0000, identity)))
        box.power_on()
        self.assertIn("mac 001c02aabbcc", box.expect("image ok"))
        box.expect("Hello World! pano_g1")

    def test_first_conversion(self):
        self.convert(test_g1flash.make_bitstream(2))

    @unittest.skipUnless(REAL.exists(), "needs make ise")
    def test_real_bitstream(self):
        self.convert(strip_bit_header(REAL.read_bytes()))
