# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""The simulated G1 on a small simulated network.

G1 starts sim_g1 and plays everything else on its network: a DHCP server, and a proxy that lets ordinary
programs on this computer, such as g1flash, reach the G1 through a normal UDP port. Tests can also send
and receive frames directly.
"""

import os
import pathlib
import random
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time

# run.py puts scripts/tools and scripts/tools/g1flash on the path.
import make_image
import test_g1flash  # for its test bitstreams
from packets import *

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUILD = pathlib.Path(os.environ.get("BUILD", ROOT / "build"))

FLASH_SIZE = 1 << 20
MAC = "00:1c:02:aa:bb:cc"

def flash_contents(zephyr=None, mac=MAC, bitstream=None):
    """A flash with a small but valid bitstream, and optionally a program."""
    flash = bytearray(b"\xff" * FLASH_SIZE)
    bits = test_g1flash.make_bitstream(1) if bitstream is None else bitstream
    flash[:len(bits)] = bits
    if zephyr is not None:
        image = make_image.zephyr_image(zephyr)
        flash[make_image.IMAGE_OFFSET:make_image.IMAGE_OFFSET + len(image)] = image
    if mac:
        identity = make_image.identity_image(mac)
        flash[make_image.IDENTITY_OFFSET:make_image.IDENTITY_OFFSET + len(identity)] = identity
    return bytes(flash)


class G1:
    """loss, duplicate, reorder and damage are the chances of each happening to a proxied packet. fast
    leaves out the assertions, and sector makes the flash's erase sectors smaller. With picture, the last frame on
    the monitor is in picture_file after power_off()."""

    def __init__(self, flash, *, dhcp=True, button=False, link=True, loss=0.0, duplicate=0.0,
                 reorder=0.0, damage=0.0, seed=1, lease=3600, fast=False, sector=None,
                 phy=1, picture=False):
        self.dhcp, self.lease = dhcp, lease
        self.faults = dict(loss=loss, duplicate=duplicate, reorder=reorder, damage=damage)
        self.random = random.Random(seed)
        self.program = BUILD / ("sim_g1_fast" if fast else "sim_g1") / "sim_g1"
        self.args = (["+button"] if button else []) + ([] if link else ["+no_link"])
        self.args += [f"+sector={sector}"] if sector else []
        self.args += [f"+phy_address={phy}"]
        self.folder = tempfile.TemporaryDirectory(prefix="g1sim-")
        self.flash_file = pathlib.Path(self.folder.name) / "flash.bin"
        self.flash_file.write_bytes(flash)
        self.picture_file = pathlib.Path(self.folder.name) / "monitor.ppm"
        self.args += [f"+picture={self.picture_file}"] if picture else []
        self.proxy = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.proxy.bind(("127.0.0.1", 0))
        self.port = self.proxy.getsockname()[1]
        self.seen_dhcp = []
        self.process = None
        self.errors = []
        self.repeated = 0               # questions that ask() had to send again
        self.packets_left = None        # the proxy stops passing packets when this reaches 0
        self.power_on()

    def power_on(self):
        self.wire = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.wire.bind(("127.0.0.1", 0))
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.bind(("127.0.0.1", 0))
            self.sim_address = s.getsockname()
        self.serial, self.frames, self.held = "", [], []
        self.mac = None
        self.lock = threading.Condition()
        self.process = subprocess.Popen(
            [self.program, f"+rom={BUILD}/loader/loader_sim.hex",
             f"+net={self.sim_address[1]}", f"+peer={self.wire.getsockname()[1]}",
             f"+flash={self.flash_file}",
             f"+flash_save={self.flash_file}",
             f"+verilator+seed+{self.random.randrange(1, 1 << 30)}", "+verilator+rand+reset+2",
             *self.args],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.running = True
        self.threads = [threading.Thread(target=t, daemon=True)
                        for t in (self._read_serial, self._network)]
        for thread in self.threads:
            thread.start()

    def power_off(self):
        """Cuts the power. An erase or program in progress is left half done."""
        if not self.process:
            return
        self.process.terminate()
        code = self.process.wait(20)
        log = self.process.stderr.read().decode()
        self.running = False
        for thread in self.threads:
            thread.join(5)
        self.wire.close()
        self.process.stdout.close()
        self.process.stderr.close()
        self.process = None
        if code or self.errors:
            raise AssertionError(f"simulation failed: {log} {self.errors}")

    def close(self):
        try:
            self.power_off()
        finally:
            self.proxy.close()
            self.folder.cleanup()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    @property
    def flash(self):
        """The flash contents. Only up to date while the power is off."""
        return self.flash_file.read_bytes()

    def command(self, text):
        self.wire.sendto(text.encode(), self.sim_address)

    def send(self, frame):
        self.wire.sendto(frame, self.sim_address)

    # Waiting for things. Limits are in real seconds, with a wide margin for a busy computer.

    def _wait(self, check, what, timeout):
        end = time.monotonic() + timeout
        with self.lock:
            while (found := check()) is None:
                left = end - time.monotonic()
                if left <= 0 or self.errors:
                    raise AssertionError(f"no {what} after {timeout} s {self.errors}; "
                                         f"serial output: {self.serial!r}")
                self.lock.wait(min(left, 0.2))
            return found

    def expect(self, text, timeout=60):
        """Waits for serial output, and removes everything up to it."""
        def check():
            if text in self.serial:
                before, _, self.serial = self.serial.partition(text)
                return before
            return None
        return self._wait(check, repr(text), timeout)

    def receive(self, wanted, timeout=20):
        """Waits for a frame that wanted(frame) accepts."""
        def check():
            for i, frame in enumerate(self.frames):
                if wanted(frame):
                    return self.frames.pop(i)
            return None
        return self._wait(check, "frame", timeout)

    def ask(self, frame, wanted, clocks=0):
        """Sends a frame until the answer comes. The MAC drops frames when its buffers are full.

        Gives the G1 at least this many clocks for each answer. Without them, a program that is slow to answer
        gets more copies of the question than it can deal with."""
        for _ in range(200):
            end = self.cycles() + clocks if clocks else 0
            self.send(frame)
            while True:
                try:
                    return self.receive(wanted, 0.1)
                except AssertionError:
                    if self.errors or self.process.poll() is not None:
                        raise
                if not clocks or self.cycles() >= end:
                    self.repeated += 1
                    break
        raise AssertionError(f"no answer from the G1; serial output: {self.serial!r}")

    def cycles(self):
        """Clock cycles since the power came on."""
        self.command("time")
        return int.from_bytes(self.receive(lambda f: len(f) == 8), sys.byteorder)

    def replug(self):
        """Takes the cable out for a moment. The PHY remembers that until the loader asks."""
        self.command("link0")
        start = self.cycles()
        while self.cycles() < start + 1000:
            pass
        self.command("link1")

    def ready(self, ip=G1_IP):
        self.expect(f"address {ip}\r\n")

    def _read_serial(self):
        while data := self.process.stdout.read1(256):
            with self.lock:
                self.serial += data.decode("latin-1")
                self.lock.notify_all()

    # The network

    def _network(self):
        try:
            while self.running:
                ready = select.select([self.wire, self.proxy], [], [], 0.02)[0]
                if self.wire in ready:
                    self._from_g1(self.wire.recv(2048))
                if self.proxy in ready:
                    payload, (_, port) = self.proxy.recvfrom(2048)
                    if self.mac:
                        self._faulty(lambda: self._to_g1(payload, port))
                if not ready and self.held:
                    self._release()
        except OSError as e:
            if self.running:
                self.errors.append(repr(e))
        except Exception as e:
            self.errors.append(repr(e))

    def _to_g1(self, payload, port):
        if self.random.random() < self.faults["damage"]:
            self.command("bad")
        self.send(udp_frame(payload, (HOST_IP, port), (self.ip, 8321), self.mac))

    def _faulty(self, deliver):
        if self.packets_left is not None:
            if self.packets_left <= 0:
                return
            self.packets_left -= 1
        if self.random.random() < self.faults["loss"]:
            return
        if self.random.random() < self.faults["reorder"]:
            self.held.append(deliver)
            return
        deliver()
        if self.random.random() < self.faults["duplicate"]:
            deliver()
        self._release()

    def _release(self):
        held, self.held = self.held, []
        for deliver in held:
            deliver()

    def _from_g1(self, frame):
        if len(frame) == 8:                 # the answer to "time"
            pass
        elif is_udp(frame):
            udp = Udp(frame)
            if udp.dst[1] == 67:
                self._serve_dhcp(udp)
            elif udp.src[1] == 8321 and udp.dst[0] == HOST_IP and udp.dst[1] >= 1024:
                self._faulty(lambda: self.proxy.sendto(udp.payload, ("127.0.0.1", udp.dst[1])))
        elif frame[12:14] == b"\x08\x06":
            self.mac, self.ip = frame[6:12], socket.inet_ntoa(frame[28:32])
        with self.lock:
            self.frames.append(frame)
            del self.frames[:-200]
            self.lock.notify_all()

    def _serve_dhcp(self, udp):
        m = udp.payload
        kind = dhcp_kind(m)
        self.seen_dhcp.append((kind, m))
        if not self.dhcp:
            return
        if kind == DISCOVER:
            self.dhcp_reply(m, OFFER)
        elif kind == REQUEST:
            assert b"\x32\x04" + socket.inet_aton(G1_IP) in m, "requested another address"
            self.dhcp_reply(m, ACK)

    def dhcp_reply(self, request, kind, *, ip=G1_IP, xid=None, server=True):
        self.send(dhcp_answer(request, kind, ip=ip, xid=xid, server=server, lease=self.lease))
