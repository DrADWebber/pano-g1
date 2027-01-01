// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Keeps the last whole frame of the display, and writes it to a PPM file.

#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

class FrameFile {
 public:
  void step(uint32_t rgb, bool visible, bool vsync_n) {
    if (visible) {
      for (int shift = 16; shift >= 0; shift -= 8) next_.push_back(static_cast<uint8_t>(rgb >> shift));
    }
    if (vsync_ && !vsync_n) {
      if (next_.size() == kSize) last_.swap(next_);
      next_.clear();
    }
    vsync_ = vsync_n;
  }

  bool write(const std::string& name) const {
    std::FILE* file = std::fopen(name.c_str(), "wb");
    if (file == nullptr) return false;
    std::fputs("P6\n640 480\n255\n", file);
    const bool good = last_.size() == kSize && std::fwrite(last_.data(), 1, kSize, file) == kSize;
    return std::fclose(file) == 0 && good;
  }

 private:
  static constexpr size_t kSize = 3 * 640 * 480;
  std::vector<uint8_t> next_, last_;
  bool vsync_ = true;
};
