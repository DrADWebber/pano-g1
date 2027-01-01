// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Keeps the samples that the codec plays, and writes them to a WAV file.

#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

class SoundFile {
 public:
  void step(bool valid, uint32_t sample) {
    if (valid) samples_.push_back(sample);
  }

  bool write(const std::string& name) const {
    std::FILE* file = std::fopen(name.c_str(), "wb");
    if (file == nullptr) return false;
    const auto size = static_cast<uint32_t>(4 * samples_.size());
    // 2 channels of 16 bits
    const uint32_t header[] = {0x46464952, 36 + size, 0x45564157, 0x20746D66, 16,   0x00020001,
                               kRate,      4 * kRate, 0x00100004, 0x61746164, size};
    const bool good = std::fwrite(header, sizeof(header), 1, file) == 1 &&
                      std::fwrite(samples_.data(), 4, samples_.size(), file) == samples_.size();
    return std::fclose(file) == 0 && good;
  }

 private:
  static constexpr uint32_t kRate = 48828;
  std::vector<uint32_t> samples_;
};
