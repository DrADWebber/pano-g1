// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
#pragma once

#include <cstdio>

// Decodes 8N1 serial data, sampling each bit in its middle.
class UartReceiver {
 public:
  explicit UartReceiver(double clocks_per_bit) : clocks_per_bit_(clocks_per_bit) {}

  // Returns the received byte, or -1.
  int step(bool line) {
    if (bit_ < 0) {
      if (last_ && !line) {
        bit_ = 0;
        wait_ = clocks_per_bit_ * 1.5;
        value_ = 0;
      }
      last_ = line;
      return -1;
    }
    wait_ -= 1.0;
    if (wait_ > 0) return -1;
    wait_ += clocks_per_bit_;
    if (bit_ < 8) {
      value_ |= static_cast<int>(line) << bit_++;
      return -1;
    }
    bit_ = -1;
    last_ = line;
    if (!line) {
      std::fprintf(stderr, "\n[sim] UART framing error\n");
      ++errors;
    }
    return value_;
  }

  // Forgets a character that a reset has cut off.
  void restart() {
    bit_ = -1;
    last_ = true;
  }

  int errors = 0;

 private:
  double clocks_per_bit_;
  double wait_ = 0;
  int bit_ = -1;
  int value_ = 0;
  bool last_ = true;
};
