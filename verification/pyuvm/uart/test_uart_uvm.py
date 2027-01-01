# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""pyuvm tests for the UART."""

import pyuvm
from uart_env import UartBaseTest


@pyuvm.test(timeout_time=200, timeout_unit="ms")
class UartTrafficTest(UartBaseTest):
    """Good frames in both directions at once, in random formats."""


@pyuvm.test(timeout_time=200, timeout_unit="ms")
class UartErrorTest(UartBaseTest):
    """As above, with parity errors, framing errors and breaks. Coverage must be complete."""

    rounds = 30
    frames = 30
    error_rate = 0.15

    def report_phase(self):
        assert not self.env.coverage.missing, f"not covered: {self.env.coverage.missing}"
