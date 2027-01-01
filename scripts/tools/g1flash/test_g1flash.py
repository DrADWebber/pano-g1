#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 A D Webber
"""Tests against a simulated G1. Run: python3 test_g1flash.py

Set G1_BITSTREAMS to a folder of real G1 .bit files to check those as well.
"""
import contextlib
import io
import json
import os
import random
import signal
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import bitstream as bs
import engine
import g1flash
import tnp
from engine import FLASH_SIZE, SECTOR, Timing
from sim_g1 import SimG1

FAST = Timing(erase_s=0.03, page_s=0, reply_s=0.5, retry_pause_s=0.01)
g1flash.GUARD_PORT = 0


def make_bitstream(seed: int, words: int = 3000, idcode: int = 0x01C3A093, cor: int = 0x020031E5) -> bytes:
    """A small bitstream with the same packet layout and checksums as a real one."""
    rng = random.Random(seed)
    crc, out = 0, [0xFFFFFFFF, 0xAA995566]

    def reg(r, w):
        nonlocal crc
        out.extend([0x30000001 | r << 13, w])
        crc = 0 if (r, w) == (bs.REG_CMD, bs.CMD_RCRC) else bs._crc_word(crc, r, w)

    for r, w in ((4, 7), (11, 0x9C), (9, cor), (14, idcode), (6, 0), (4, 9), (1, 0), (4, 1)):
        reg(r, w)
    frames = [rng.getrandbits(32) for _ in range(words)]
    out += [0x30004000, 0x50000000 | words] + frames
    for w in frames:
        crc = bs._crc_word(crc, 2, w)
    out.append(crc)
    crc = 0
    out += [0x20000000] * 8
    for r, w in ((4, 10), (4, 3), (4, 5), (5, 0)):
        reg(r, w)
    out += [0x30000001, crc]
    reg(4, 13)
    return struct.pack(f">{len(out)}I", *out) + b"\x20\0\0\0" * 4


def bit_file(raw: bytes, part: bytes = b"3s1600efg320") -> bytes:
    fields = b"".join(k + struct.pack(">H", len(v) + 1) + v + b"\0"
                      for k, v in ((b"a", b"x.ncd"), (b"b", part), (b"c", b"2000/01/01"), (b"d", b"12:00:00")))
    return b"\0\x09" + b"\x0f\xf0" * 4 + b"\0" + b"\0\x01" + fields + b"e" + struct.pack(">I", len(raw)) + raw


def make_flash(seed: int = 1) -> bytes:
    f = bytearray(b"\xff" * FLASH_SIZE)
    b = make_bitstream(seed)
    f[:len(b)] = b
    f[0xF0000:0xF0010] = b"device settings!"
    return bytes(f)


class BitstreamTest(unittest.TestCase):
    def bad(self, data, text):
        with self.assertRaisesRegex(bs.BitstreamError, text):
            bs.validate(bs.strip_bit_header(data))

    def test_good(self):
        raw = make_bitstream(1)
        self.assertEqual(bs.validate(raw).crc_checks, 2)
        self.assertEqual(bs.strip_bit_header(bit_file(raw)), raw)

    def test_every_kind_of_damage(self):
        raw = make_bitstream(1)
        for pos in (400, 6000, len(raw) - 60):
            broken = bytearray(raw)
            broken[pos] ^= 4
            with self.assertRaises(bs.BitstreamError):
                bs.validate(bytes(broken))
        self.bad(raw[:5000], "truncated")
        self.bad(raw[:-28], "truncated")
        self.bad(bit_file(raw)[:-40], "truncated")
        self.bad(b"\xff" * 5000, "sync word")
        self.bad(b"", "sync word")

    def test_wrong_target(self):
        self.bad(make_bitstream(1, idcode=0x0401D093), "chip ID")
        self.bad(bit_file(make_bitstream(1), b"6slx150fgg484"), "3s1600e")
        self.bad(make_bitstream(1, cor=0x020131E5), "JtagClk")

    def test_silicon_revision_is_ignored(self):
        bs.validate(make_bitstream(1, idcode=0x11C3A093))

    @unittest.skipUnless(os.environ.get("G1_BITSTREAMS"), "G1_BITSTREAMS not set")
    def test_real_files(self):
        files = list(Path(os.environ["G1_BITSTREAMS"]).rglob("*.bit"))
        seen = {"g1": 0, "other": 0}
        for f in files:
            data = f.read_bytes()
            if b"3s1600e" in data[:200]:
                raw = bytearray(bs.strip_bit_header(data))
                bs.validate(bytes(raw))
                raw[len(raw) // 2] ^= 1
                self.bad(bytes(raw), "CRC")
                seen["g1"] += 1
            else:
                self.bad(data, "3s1600e")
                seen["other"] += 1
        self.assertTrue(seen["g1"])
        print(f"\nreal bitstreams checked: {seen}")


class FlowTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.stock = make_flash()
        self.new = self.dir / "new.bit"
        self.new.write_bytes(bit_file(make_bitstream(2)))

    def sim(self, **kw) -> SimG1:
        s = SimG1(kw.pop("flash", self.stock), **kw)
        self.addCleanup(s.close)
        return s

    def run_cmd(self, sim, cmd, *args, yes=True, timing=FAST):
        argv = ["--port", str(sim.port), cmd, "127.0.0.1", *map(str, args), "--store", str(self.dir / "store")]
        if yes and cmd in ("write", "restore", "resume"):
            argv.append("--yes")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = g1flash.main(argv, timing)
        self.text = out.getvalue()
        return rc

    def expected(self) -> bytes:
        want = bytearray(self.stock)
        b = make_bitstream(2)
        want[:len(b)] = b
        return bytes(want)

    def pending(self):
        return list((self.dir / "store").rglob("pending.bin"))

    def assert_untouched(self, sim, text):
        self.assertIn(text, self.text)
        self.assertEqual(sim.erases, [])
        self.assertEqual(bytes(sim.flash), self.stock)

    # --- normal use

    def test_backup_write_verify_restore(self):
        s = self.sim(erase_s=0.01)
        stock = self.dir / "stock.bin"
        self.assertEqual(self.run_cmd(s, "info"), 0)
        self.assertEqual(self.run_cmd(s, "backup", stock), 0)
        self.assertEqual(stock.read_bytes(), self.stock)
        self.assertEqual(s.erases, [])
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 0, self.text)
        self.assertEqual(bytes(s.flash), self.expected())
        self.assertFalse(s.unlocked)
        self.assertEqual(s.locked_writes, 0)
        self.assertEqual(self.run_cmd(s, "verify", self.new), 0)
        self.assertEqual(self.run_cmd(s, "verify", stock), 1)
        self.assertEqual(self.run_cmd(s, "restore", stock), 0, self.text)
        self.assertEqual(bytes(s.flash), self.stock)
        self.assertEqual(self.pending(), [])

    def test_only_changed_sectors_and_trial_first(self):
        s = self.sim()
        fw = self.dir / "fw.bin"
        fw.write_bytes(b"firmware" * 100 + b"x")
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new, "--data", f"0xC0000:{fw}"), 0, self.text)
        self.assertEqual(s.erases, [14, 14, 12, 0])       # trial sector twice, then high to low
        self.assertEqual(bytes(s.flash[0xC0000:0xC0000 + 801]), fw.read_bytes())
        self.assertEqual(s.flash[0xF0000:0xF0010], b"device settings!")
        n = len(s.erases)
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 0)
        self.assertIn("already matches", self.text)
        self.assertEqual(len(s.erases), n)

    def test_dry_run_and_no_confirmation(self):
        s = self.sim()
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new, "--dry-run"), 0)
        self.assert_untouched(s, "Dry run")
        with mock.patch("builtins.input", return_value="nope"):
            self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new, yes=False), 1)
        self.assert_untouched(s, "not confirmed")

    # --- bad network and bad flash

    def test_poor_network(self):
        s = self.sim(loss=0.004, dup=0.02, reorder=0.01, erase_s=0.02, seed=int(os.environ.get("G1_SEED", 7)))
        quick = Timing(erase_s=0.03, page_s=0, reply_s=0.08, retry_pause_s=0.001)
        with mock.patch.object(tnp, "RESEND_S", 0.02):
            rc = self.run_cmd(s, "write", "--bitstream", self.new, timing=quick)
        self.assertEqual(rc, 0, self.text)
        self.assertEqual(bytes(s.flash), self.expected())
        self.assertGreater(s.sessions, 1)                  # it really did have to reconnect

    def test_bad_write_and_failed_erase_are_retried(self):
        s = self.sim()
        s.flip_write_at = {1500}
        s.fail_erase = {0: 1}
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 0, self.text)
        self.assertIn("did not erase", self.text)
        self.assertIn("read back wrong", self.text)
        self.assertEqual(bytes(s.flash), self.expected())

    def test_unreliable_read_stops_backup(self):
        s = self.sim()
        s.flip_read = {0x1234: 1}
        self.assertEqual(self.run_cmd(s, "backup"), 1)
        self.assertIn("two reads of the flash differ", self.text)
        self.assertEqual(list((self.dir / "store").rglob("*.bin")), [])

    def test_flash_that_cannot_be_written_is_caught_on_spare_sector(self):
        s = self.sim()
        s.flip_write_at = set(range(1, 100000))
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 1, self.text)
        self.assertIn("trial write failed", self.text)
        self.assertEqual(set(s.erases), {14})
        self.assertEqual(bytes(s.flash[:0xE0000]), self.stock[:0xE0000])

    # --- interruptions

    def interrupted(self, **kw):
        s = self.sim(**kw)
        s.offline_after_writes = 1500                      # partway through sector 0
        quick = Timing(erase_s=0.01, page_s=0, reply_s=0.05, retry_pause_s=0.001)
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new, timing=quick), 3, self.text)
        self.assertIn("DO NOT POWER OFF", self.text)
        self.assertNotEqual(bytes(s.flash), self.stock)
        self.assertEqual(self.pending()[0].read_bytes(), self.expected())
        s.offline_after_writes = None
        return s

    def test_disconnect_then_resume(self):
        s = self.interrupted()
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 1)
        self.assertIn("did not finish", self.text)
        self.assertEqual(self.run_cmd(s, "resume"), 0, self.text)
        self.assertEqual(bytes(s.flash), self.expected())
        self.assertEqual(self.pending(), [])

    def test_disconnect_then_go_back_to_stock(self):
        s = self.interrupted()
        backup = next(p for p in (self.dir / "store").rglob("2*.bin"))
        self.assertEqual(self.run_cmd(s, "restore", backup), 1)
        self.assertEqual(self.run_cmd(s, "restore", backup, "--discard-pending"), 0, self.text)
        self.assertEqual(bytes(s.flash), self.stock)

    def test_ctrl_c_finishes_the_sector_and_can_resume(self):
        s = self.sim()
        fw = self.dir / "fw.bin"
        fw.write_bytes(b"A" * 1024)

        def hit(sim):
            if sim.writes == 300:                          # trial sector uses 256, then sector 12
                os.kill(os.getpid(), signal.SIGINT)
        s.on_write = hit
        rc = self.run_cmd(s, "write", "--bitstream", self.new, "--data", f"0xC0000:{fw}")
        self.assertEqual(rc, 3, self.text)
        self.assertEqual(bytes(s.flash[0xC0000:0xC0400]), b"A" * 1024)
        self.assertEqual(bytes(s.flash[:SECTOR]), self.stock[:SECTOR])
        self.assertEqual(self.run_cmd(s, "resume"), 0, self.text)
        self.assertEqual(bytes(s.flash[:SECTOR]), self.expected()[:SECTOR])

    # --- mistakes that must be refused before anything is erased

    def test_bad_files(self):
        s = self.sim()
        bad = self.dir / "bad.bin"
        for data in (make_bitstream(2)[:9000], make_bitstream(2, idcode=0x0401D093), b"hello", b""):
            bad.write_bytes(data)
            self.assertEqual(self.run_cmd(s, "write", "--bitstream", bad), 1)
            self.assert_untouched(s, "REFUSED")
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.dir / "missing.bit"), 1)
        self.assertEqual(self.run_cmd(s, "write"), 1)

    def test_data_mistakes(self):
        s = self.sim()
        d = self.dir / "d.bin"
        d.write_bytes(b"z" * 1000)
        for spec, text in ((f"0x1000:{d}", "bootable"), (f"0xFFF00:{d}", "does not fit"),
                           (f"-4:{d}", "OFFSET"), (str(d), "OFFSET")):
            self.assertEqual(self.run_cmd(s, "write", f"--data={spec}"), 1)
            self.assert_untouched(s, text)
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new, f"--data=0x100:{d}"), 1)
        self.assert_untouched(s, "overlaps")

    def test_backup_from_other_or_damaged(self):
        a, b = self.sim(), self.sim(mac="00:1c:02:aa:bb:cc")
        f = self.dir / "a.bin"
        self.assertEqual(self.run_cmd(a, "backup", f), 0)
        self.assertEqual(self.run_cmd(b, "restore", f), 1)
        self.assert_untouched(b, "this backup is from 00:1c:02:63:71:62")
        raw = bytearray(f.read_bytes())
        raw[0xF0000] ^= 1
        f.write_bytes(raw)
        self.assertEqual(self.run_cmd(a, "restore", f), 1)
        self.assert_untouched(a, "does not match the checksum")

    def test_unsupported_firmware(self):
        s = self.sim(rev=0x0003000C)
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 1)
        self.assert_untouched(s, "too old")

    def test_unrecognised_current_flash(self):
        self.stock = b"\xff" * FLASH_SIZE
        s = self.sim()
        self.assertEqual(self.run_cmd(s, "write", "--bitstream", self.new), 1)
        self.assert_untouched(s, "current flash does not hold")

    def test_address_taken_over_by_another_g1(self):
        s = self.sim()
        dev = engine.Device("127.0.0.1", s.port, FAST)
        s.mac = bytes.fromhex("001c02000001")
        dev.close()
        with self.assertRaisesRegex(engine.Refused, "different device"):
            dev.read(0, 64)

    def test_no_device(self):
        s = self.sim()
        s.offline_after_writes = 0
        with mock.patch.object(tnp, "RESEND_S", 0.05):
            self.assertEqual(self.run_cmd(s, "info", timing=Timing(reply_s=0.05, retry_pause_s=0.001)), 1)
        self.assertIn("no answer", self.text)

    def test_discover(self):
        s = self.sim()
        self.assertEqual(g1flash.tnp.discover(["127.0.0.1"], 0.4, s.port), {"127.0.0.1": 0x00050000})

    def test_backup_metadata(self):
        s = self.sim()
        self.assertEqual(self.run_cmd(s, "backup"), 0)
        meta = json.loads(next((self.dir / "store").rglob("*.json")).read_text())
        self.assertEqual(meta["mac"], "00:1c:02:63:71:62")
        self.assertEqual(meta["size"], FLASH_SIZE)


if __name__ == "__main__":
    unittest.main()
