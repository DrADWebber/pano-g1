# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""g1flash writing, checking and restoring through the loader."""

import random

import g1
import test_g1flash
import tnp
from flash_case import FlashCase, overlay

OLD = overlay(g1.flash_contents(bitstream=test_g1flash.make_bitstream(1, words=1500)),
              (0x20000, random.Random(3).randbytes(5000)))      # beyond what the tool sees
NEW_BITS = test_g1flash.make_bitstream(2, words=1500)
DATA = random.Random(4).randbytes(1001)


class WriteTest(FlashCase):
    def write(self, box):
        bits, data = self.file("new.bit", NEW_BITS), self.file("data.bin", DATA)
        return self.tool(box, "write", "--bitstream", bits, "--data", f"0x7123:{data}")

    def test_write_and_restore(self):
        box = self.start(OLD, button=True)
        backup = self.folder / "stock.bin"
        self.assertIn("valid G1 bitstream", self.tool(box, "backup", backup))
        self.assertIn("Success", self.write(box))
        self.tool(box, "verify", self.folder / "new.bit")
        new = overlay(OLD, (0, NEW_BITS), (0x7123, DATA))
        self.assertSameFlash(self.flash_after_power_off(box), new)
        box.power_on()
        box.ready()
        self.assertIn("Success", self.tool(box, "restore", backup))
        self.assertSameFlash(self.flash_after_power_off(box), OLD)

    def test_poor_network(self):
        """Packets are lost, repeated, swapped and damaged on the way."""
        box = self.start(OLD, button=True, loss=0.01, duplicate=0.02, reorder=0.01, damage=0.01, seed=7)
        self.assertIn("Success", self.write(box))
        self.assertSameFlash(self.flash_after_power_off(box),
                             overlay(OLD, (0, NEW_BITS), (0x7123, DATA)))

    def test_info_and_discover(self):
        box = self.start(OLD)
        found = tnp.discover(["127.0.0.1"], 1.5, box.port)
        self.assertEqual(found, {"127.0.0.1": 0x00050000})
        text = self.tool(box, "info")
        self.assertIn(f"MAC {g1.MAC}, board 0x00050000, firmware 256.1", text)
        self.assertIn("Looks like a Xilinx bitstream", text)
