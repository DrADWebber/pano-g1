# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Runs the real g1flash command against the simulated G1."""

import contextlib
import io
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

import engine
import g1
import g1flash

# An erase takes 0.75 million clocks here, under a second. The loader does not answer until it ends.
TIMING = engine.Timing(erase_s=0.7, page_s=0, reply_s=3.0, retry_pause_s=0.1)
SMALL_FLASH, SMALL_SECTOR = 0x10000, 0x1000


class Copy(io.StringIO):
    """Keeps what g1flash prints, and also shows it, so that a test that is stopped tells how far it got."""

    def write(self, text):
        sys.stderr.write(text)
        sys.stderr.flush()
        return super().write(text)


class FlashCase(unittest.TestCase):
    """With small = True, the flash has 4 KB sectors and the tool sees only the first 16 of them. The
    whole procedure is the same but takes a minute instead of ten."""

    small = True

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        if self.small:
            for module, name, value in (
                    (engine, "FLASH_SIZE", SMALL_FLASH), (engine, "SECTOR", SMALL_SECTOR),
                    (engine, "BLANK_SECTOR", b"\xff" * SMALL_SECTOR),
                    (engine, "SECTORS", SMALL_FLASH // SMALL_SECTOR),
                    (g1flash, "FLASH_SIZE", SMALL_FLASH)):
                patch = mock.patch.object(module, name, value)
                patch.start()
                self.addCleanup(patch.stop)

    def start(self, flash, **options):
        box = g1.G1(flash, fast=True, sector=SMALL_SECTOR if self.small else None, **options)
        self.addCleanup(box.close)
        box.ready()
        return box

    def file(self, name, data):
        path = self.folder / name
        path.write_bytes(data)
        return path

    def tool(self, box, command, *args, expect=0):
        """Runs g1flash and checks its exit code. Returns what it printed."""
        store = [] if command == "discover" else ["--store", str(self.folder / "store")]
        host = [] if command == "discover" else ["127.0.0.1"]
        yes = ["--yes"] if command in ("write", "restore", "resume") else []
        argv = ["--port", str(box.port), command, *host, *map(str, args), *store, *yes]
        out = Copy()
        with contextlib.redirect_stdout(out):
            code = g1flash.main(argv, TIMING)
        self.assertEqual(code, expect, out.getvalue())
        return out.getvalue()

    def flash_after_power_off(self, box):
        box.power_off()
        return box.flash

    def assertSameFlash(self, got, want):
        bad = [i for i in range(len(want)) if got[i] != want[i]] if got != want else []
        self.assertFalse(bad, f"{len(bad)} bytes differ, from 0x{bad[0]:X}" if bad else "")


def overlay(flash, *parts):
    flash = bytearray(flash)
    for offset, data in parts:
        flash[offset:offset + len(data)] = data
    return bytes(flash)
