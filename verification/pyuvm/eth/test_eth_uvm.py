# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""pyuvm tests for the Ethernet MAC."""

import pyuvm
from eth_env import EthBaseTest


@pyuvm.test(timeout_time=2000, timeout_unit="ms")
class EthTrafficTest(EthBaseTest):
    """Good and damaged frames in both directions at once, with a slow reader. Coverage must be
    complete."""

    def report_phase(self):
        assert not self.env.coverage.missing, f"not covered: {self.env.coverage.missing}"
