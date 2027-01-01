// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Descriptions and reports of USB gamepads, as our driver reads them (sw/zephyr/drivers/hid_pad.c). It makes up gamepads with
// fields in random places, and reports of random states. Then it damages the descriptions; the sanitizers watch the driver.
//
//   hid-pad [seed]

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

extern "C" {
#include "hid_pad.h"
}

namespace {

using Bytes = std::vector<uint8_t>;
std::mt19937 rng;
int below(int n) { return static_cast<int>(rng() % static_cast<unsigned>(n)); }

int tests = 0, passed = 0;
void result(const char* what, bool good) {
  ++tests;
  passed += good;
  if (!good) std::printf("FAIL hid-pad/%s: wrong result\n", what);
}

constexpr uint16_t kUp = 1, kDown = 2, kLeft = 4, kRight = 8;

struct Field {
  int offset, bits;
  uint32_t value;
};

// Items with the shortest form of a value, or now and then a longer one
void item(Bytes& to, int tag, int64_t value, bool is_signed = false) {
  int size = 0;
  if (is_signed ? (value >= -128 && value < 128) : value < 256) size = 1;
  else if (is_signed ? (value >= -32768 && value < 32768) : value < 65536) size = 2;
  else size = 4;
  if (below(8) == 0 && size < 4 && tag != 0x08) size *= 2;
  to.push_back(static_cast<uint8_t>(tag | (size == 4 ? 3 : size)));
  for (int i = 0; i < size; ++i) to.push_back(static_cast<uint8_t>(value >> (8 * i)));
}

struct Pad {
  Bytes description, report;
  uint16_t held = 0;
  std::vector<Field> fields;
  int bits = 0;

  void add(int size, int64_t value) {
    fields.push_back({bits, size, static_cast<uint32_t>(value)});
    bits += size;
  }
};

Pad random_pad() {
  Pad pad;
  Bytes& d = pad.description;
  const int id = below(2) ? 1 + below(255) : 0;
  item(d, 0x04, 1);
  item(d, 0x08, 4 + below(2));
  item(d, 0xA0, 1);
  if (id) {
    item(d, 0x84, id);
    pad.add(8, id);
  }
  const int parts = 3 + below(3);
  bool has_buttons = false, has_axes = false, has_hat = false;
  for (int part = 0; part < parts; ++part) {
    const int kind = part == 0 ? 0 : below(4);
    if (kind == 0 && !has_buttons) {
      has_buttons = true;
      const int count = below(2) ? 1 + below(4) : 5 + below(12);
      static const uint16_t few[] = {0x10, 0x20, 0x40, 0x80};
      static const uint16_t many[] = {0x40, 0x10, 0x20, 0x80, 0x100, 0x200, 0x100, 0x200, 0x400, 0x800};
      item(d, 0x04, 9);
      item(d, 0x18, 1);
      item(d, 0x28, count);
      item(d, 0x14, 0, true);
      item(d, 0x24, 1, true);
      item(d, 0x74, 1);
      item(d, 0x94, count);
      item(d, 0x80, 2);
      for (int i = 0; i < count; ++i) {
        const int down = below(3) == 0;
        pad.add(1, down);
        if (down && count <= 4) pad.held |= few[i];
        if (down && count > 4 && i < 10) pad.held |= many[i];
      }
    } else if (kind == 1 && !has_axes) {
      has_axes = true;
      const int size = below(2) ? 8 : 10 + below(7);
      const bool is_signed = below(2);
      const int64_t min = is_signed ? -(1ll << (size - 1)) : 0, max = min + (1ll << size) - 1;
      const bool inner = below(2);  // in a collection of its own, which is not an application
      item(d, 0x04, 1);
      if (inner) {
        item(d, 0x08, 1);
        item(d, 0xA0, 0);
      }
      item(d, 0x08, 0x30);
      item(d, 0x08, 0x31);
      item(d, 0x08, 0x35);  // something else
      item(d, 0x14, min, true);
      // Many devices write 255 as one byte.
      if (max == 255 && below(2)) {
        d.push_back(0x25);
        d.push_back(0xFF);
      } else {
        item(d, 0x24, max, true);
      }
      item(d, 0x74, size);
      item(d, 0x94, 3);
      item(d, 0x80, 2);
      for (int axis = 0; axis < 3; ++axis) {
        const int place = below(3);  // low, middle, high
        const int64_t range = max - min;
        const int64_t value = min + (place == 0 ? below(static_cast<int>(range / 5)) : place == 1 ? range / 2 : range - range / 5);
        pad.add(size, value);
        if (axis == 0) pad.held |= place == 0 ? kLeft : place == 2 ? kRight : 0;
        if (axis == 1) pad.held |= place == 0 ? kUp : place == 2 ? kDown : 0;
      }
      if (inner) d.push_back(0xC0);
    } else if (kind == 2 && !has_hat) {
      has_hat = true;
      const int first = below(2);
      static const uint8_t ways[] = {kUp, kUp | kRight, kRight, kRight | kDown, kDown, kDown | kLeft, kLeft, kLeft | kUp};
      item(d, 0x04, 1);
      item(d, 0x08, 0x39);
      item(d, 0x14, first, true);
      item(d, 0x24, first + 7, true);
      item(d, 0x74, 4);
      item(d, 0x94, 1);
      item(d, 0x80, 0x42);
      const int way = below(9);
      pad.add(4, way == 8 ? (first ? 0 : 15) : first + way);
      if (way < 8) pad.held |= ways[way];
    } else {  // unused bits, or values of the maker's own
      const int count = 1 + below(12);
      item(d, 0x04, 0xFF00);
      item(d, 0x08, 0x30);
      item(d, 0x74, 1);
      item(d, 0x94, count);
      item(d, 0x80, below(2) ? 3 : 2);
      for (int i = 0; i < count; ++i) pad.add(1, below(2));
    }
  }
  d.push_back(0xC0);
  pad.report.assign(static_cast<size_t>((pad.bits + 7) / 8), 0);
  for (const Field& f : pad.fields) {
    for (int i = 0; i < f.bits; ++i) {
      const int bit = f.offset + i;
      pad.report[static_cast<size_t>(bit / 8)] |= static_cast<uint8_t>((f.value >> i & 1) << (bit % 8));
    }
  }
  return pad;
}

}  // namespace

int main(int argc, char** argv) {
  rng.seed(argc > 1 ? static_cast<unsigned>(std::atoi(argv[1])) : 1);
  hid_pad parsed;

  for (int i = 0; i < 3000; ++i) {
    const Pad pad = random_pad();
    uint16_t held = 0;
    const bool good = hid_pad_parse(&parsed, pad.description.data(), pad.description.size()) &&
                      hid_pad_report(&parsed, pad.report.data(), pad.report.size(), &held);
    result("random", good && held == pad.held);

    if (parsed.numbered) {
      Bytes other = pad.report;
      other[0] ^= 1;
      uint16_t before = 0x5555;
      result("other_report", !hid_pad_report(&parsed, other.data(), other.size(), &before) && before == 0x5555);
    }

    // Damaged ones may mean anything, but must not do harm.
    Bytes bad = pad.description;
    for (int n = 1 + below(6); n > 0; --n) bad[static_cast<size_t>(below(static_cast<int>(bad.size())))] = static_cast<uint8_t>(rng());
    if (below(3) == 0) bad.resize(static_cast<size_t>(below(static_cast<int>(bad.size()) + 1)));
    bad.shrink_to_fit();
    if (hid_pad_parse(&parsed, bad.data(), bad.size())) {
      Bytes report(static_cast<size_t>(below(70)));
      for (uint8_t& byte : report) byte = static_cast<uint8_t>(rng());
      report.shrink_to_fit();
      hid_pad_report(&parsed, report.data(), report.size(), &held);
    }
    Bytes noise(static_cast<size_t>(below(200)));
    for (uint8_t& byte : noise) byte = static_cast<uint8_t>(rng());
    hid_pad_parse(&parsed, noise.data(), noise.size());
    xbox_pad_report(noise.data(), noise.size(), &held);
  }

  // A mouse and volume keys are no gamepads.
  const Bytes mouse = {0x05, 1, 0x09, 2, 0xA1, 1, 0x09, 1, 0xA1, 0, 0x05, 9, 0x19, 1, 0x29, 3, 0x15, 0, 0x25, 1, 0x95, 3, 0x75, 1, 0x81, 2,
                       0x95, 1, 0x75, 5, 0x81, 1, 0x05, 1, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7F, 0x75, 8, 0x95, 2, 0x81, 6,
                       0xC0, 0xC0};
  result("mouse", !hid_pad_parse(&parsed, mouse.data(), mouse.size()));

  // Up, back, A and X, with the stick to the left
  uint16_t held = 0;
  Bytes xbox(20);
  xbox[1] = 20;
  xbox[2] = 0x21;
  xbox[3] = 0x50;
  xbox[7] = 0x80;
  result("xbox", xbox_pad_report(xbox.data(), xbox.size(), &held) && held == (0x001 | 0x400 | 0x010 | 0x040 | 0x004));
  result("xbox_short", !xbox_pad_report(xbox.data(), 13, &held));
  xbox[0] = 1;
  result("xbox_other", !xbox_pad_report(xbox.data(), xbox.size(), &held));

  std::printf("RESULT %d of %d checks\n", passed, tests);
  return passed == tests ? 0 : 1;
}
