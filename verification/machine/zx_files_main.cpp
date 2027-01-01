// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Files for the ZX Spectrum, as our driver reads them (sw/zephyr/drivers/zx_files.c). It writes snapshots of random
// states in each format. The core then runs the program that the driver made of them, and must have that state when it
// reaches the snapshot's program. Tapes are compared with the blocks that they should become.
//
//   zx-files [seed]

#include <array>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <random>
#include <vector>

#include "Vzx_core.h"
#include "Vzx_core___024root.h"
#include "verilated.h"
#include "zx_files.h"

namespace {

using Bytes = std::vector<uint8_t>;
std::mt19937 rng;
int below(int n) { return static_cast<int>(rng() % n); }

int tests = 0, passed = 0;
void result(const char* what, bool good) {
  ++tests;
  passed += good;
  if (!good) std::printf("FAIL zx-files/%s: wrong result\n", what);
}

void add16(Bytes& to, int value) {
  to.push_back(value & 0xFF);
  to.push_back(value >> 8 & 0xFF);
}
void append(Bytes& to, const Bytes& more) { to.insert(to.end(), more.begin(), more.end()); }

struct State {
  // af, bc, de, hl, the other four, ix, iy, sp, pc
  std::array<uint16_t, 12> r;
  uint8_t i, refresh, im, border, page, selected;
  bool interrupts;
  std::array<uint8_t, 16> sound;
  std::vector<Bytes> banks;
};
enum { AF, BC, DE, HL, AF2, BC2, DE2, HL2, IX, IY, SP, PC };

State random_state() {
  State s;
  for (auto& r : s.r) r = rng();
  s.r[SP] = 0x4002 + below(0xBF00);
  s.r[PC] = 0x4000 + below(0xBFF0);
  s.i = rng();
  s.refresh = rng();
  s.im = below(3);
  s.border = below(8);
  s.page = below(64);
  s.selected = below(16);
  s.interrupts = below(2);
  for (auto& v : s.sound) v = rng();
  // Long runs, single bytes, and many ED, which are special in a .z80
  for (int b = 0; b < 8; ++b) {
    Bytes bank;
    while (bank.size() < 0x4000) {
      const uint8_t value = below(3) == 0 ? 0xED : rng();
      bank.insert(bank.end(), below(3) == 0 ? 1 + below(600) : 1, value);
    }
    bank.resize(0x4000);
    s.banks.push_back(bank);
  }
  return s;
}

Bytes sna(State& s, bool big) {
  Bytes f = {s.i};
  for (int r : {HL2, DE2, BC2, AF2, HL, DE, BC, IY, IX}) add16(f, s.r[r]);
  f.push_back(s.interrupts ? 4 : 0);
  f.push_back(s.refresh);
  add16(f, s.r[AF]);
  if (!big) {
    // The address is on the stack.
    const int at = s.r[SP] - 2;
    for (int i = 0; i < 2; ++i) {
      const int a = at + i;
      s.banks[a >> 14 == 1 ? 5 : a >> 14 == 2 ? 2 : 0][a & 0x3FFF] = s.r[PC] >> 8 * i & 0xFF;
    }
    add16(f, at);
  } else {
    add16(f, s.r[SP]);
  }
  f.push_back(s.im);
  f.push_back(s.border);
  const int top = big ? s.page & 7 : 0;
  for (int b : {5, 2, top}) append(f, s.banks[b]);
  if (big) {
    add16(f, s.r[PC]);
    f.push_back(s.page);
    f.push_back(0);
    for (int b = 0; b < 8; ++b) {
      if (b != 5 && b != 2 && b != top) append(f, s.banks[b]);
    }
  }
  return f;
}

Bytes packed(const Bytes& from) {
  Bytes to;
  bool after_ed = false;       // the last byte is an ED that stands for itself
  for (size_t i = 0; i < from.size();) {
    size_t n = 1;
    while (i + n < from.size() && n < 255 && from[i + n] == from[i]) ++n;
    // A run must not begin right after it.
    if ((n >= 5 || (from[i] == 0xED && n >= 2)) && !after_ed) {
      to.insert(to.end(), {0xED, 0xED, static_cast<uint8_t>(n), from[i]});
      i += n;
      after_ed = false;
    } else {
      after_ed = from[i] == 0xED;
      to.push_back(from[i++]);
    }
  }
  return to;
}

// version 1 to 3
Bytes z80(const State& s, int version, bool big, bool pack) {
  Bytes f;
  f.push_back(s.r[AF] >> 8);
  f.push_back(s.r[AF] & 0xFF);
  add16(f, s.r[BC]);
  add16(f, s.r[HL]);
  add16(f, version == 1 ? s.r[PC] : 0);
  add16(f, s.r[SP]);
  f.push_back(s.i);
  f.push_back(s.refresh & 0x7F);
  f.push_back(s.refresh >> 7 | s.border << 1 | (version == 1 && pack ? 0x20 : 0));
  for (int r : {DE, BC2, DE2, HL2}) add16(f, s.r[r]);
  f.push_back(s.r[AF2] >> 8);
  f.push_back(s.r[AF2] & 0xFF);
  add16(f, s.r[IY]);
  add16(f, s.r[IX]);
  f.push_back(s.interrupts);
  f.push_back(s.interrupts);
  f.push_back(s.im | 0x40);
  if (version == 1) {
    Bytes all;
    for (int b : {5, 2, 0}) append(all, s.banks[b]);
    append(f, pack ? packed(all) : all);
    if (pack) append(f, {0x00, 0xED, 0xED, 0x00});
    return f;
  }
  const int more = version == 2 ? 23 : 54;
  add16(f, more);
  add16(f, s.r[PC]);
  f.push_back(big ? (version == 2 ? 3 : 4) : 0);
  f.push_back(big ? s.page : 0);
  f.push_back(0);
  f.push_back(0);
  f.push_back(s.selected);
  f.insert(f.end(), s.sound.begin(), s.sound.end());
  f.resize(32 + more);
  for (int b = 0; b < 8; ++b) {
    if (!big && b != 0 && b != 2 && b != 5) continue;
    const Bytes data = pack ? packed(s.banks[b]) : s.banks[b];
    add16(f, pack ? static_cast<int>(data.size()) : 0xFFFF);
    f.push_back(big ? b + 3 : b == 0 ? 5 : b == 2 ? 4 : 8);
    append(f, data);
  }
  return f;
}

// A zlib stream with one stored block
Bytes zlib(const Bytes& from) {
  Bytes to = {0x78, 0x01, 0x01};
  add16(to, static_cast<int>(from.size()));
  add16(to, ~static_cast<int>(from.size()));
  append(to, from);
  append(to, {0, 0, 0, 0});  // its check, which our reader does not need
  return to;
}

Bytes szx(const State& s, bool big, bool pack) {
  Bytes f = {'Z', 'X', 'S', 'T', 1, 4, static_cast<uint8_t>(big ? 2 + below(4) : below(2)), 0};
  const auto chunk = [&f](const char* name, const Bytes& data) {
    f.insert(f.end(), name, name + 4);
    add16(f, static_cast<int>(data.size() & 0xFFFF));
    add16(f, static_cast<int>(data.size() >> 16));
    append(f, data);
  };
  chunk("CRTR", Bytes(static_cast<size_t>(below(50)), 'x'));
  Bytes registers;
  for (int r : {AF, BC, DE, HL, AF2, BC2, DE2, HL2, IX, IY, SP, PC}) add16(registers, s.r[r]);
  append(registers, {s.i, s.refresh, s.interrupts, s.interrupts, s.im, 0, 0, 0, 0, 0, 0, 0, 0});
  Bytes sound = {0, s.selected};
  sound.insert(sound.end(), s.sound.begin(), s.sound.end());
  for (int b = 0; b < 8; ++b) {
    if (!big && b != 0 && b != 2 && b != 5) continue;
    Bytes page = {pack, 0, static_cast<uint8_t>(b)};
    append(page, pack ? zlib(s.banks[b]) : s.banks[b]);
    chunk("RAMP", page);
    if (b == 2) chunk("Z80R", registers);
  }
  chunk("SPCR", {s.border, static_cast<uint8_t>(big ? s.page : 0), 0, 0, 0, 0, 0, 0});
  if (big) chunk("AY\0\0", sound);
  return f;
}

// Does the core have the state when it gets to the snapshot's program?
bool run(const State& s, const Bytes& file, bool machine_big, bool file_big, bool has_sound) {
  Bytes memory(1 << 21, 0);
  if (const int ret = zx_read_snapshot(memory.data(), machine_big, file.data(), file.size()); ret != 0) {
    std::printf("error %d\n", ret);
    return false;
  }
  VerilatedContext ctx;
  auto top = std::make_unique<Vzx_core>(&ctx);
  auto* root = top->rootp;
  top->cart_i = 2 | machine_big;
  top->unlimited_i = 1;
  top->pix_ready_i = 1;
#define CORE(name) root->zx_core__DOT__##name
#define CPU(name) root->zx_core__DOT__u_cpu__DOT__##name
  for (int clock = 0;; ++clock) {
    top->rst_ni = clock > 1;
    top->clk_i = 0;
    top->mem_ready_i = 0;
    top->eval();
    if (top->mem_valid_o) {
      top->mem_ready_i = 1;
      if (top->mem_we_o) memory[top->mem_addr_o] = top->mem_wdata_o;
      else top->mem_rdata_i = memory[top->mem_addr_o];
      top->eval();
    }
    // At the start of an instruction
    if (clock > 10 && CPU(state_q) == 1 && CPU(pc_q) == s.r[PC]) break;
    if (clock > 100'000) {
      std::printf("the program does not start\n");
      return false;
    }
    top->clk_i = 1;
    top->eval();
  }
  const int set = CPU(exx_q) * 4;
  const int page = file_big ? s.page : 0x30;
  bool good = true;
  const auto check = [&good](const char* name, int got, int want) {
    if (got != want) std::printf("%s is %04x, not %04x\n", name, got, want);
    good &= got == want;
  };
  check("af", CPU(a_q) << 8 | CPU(f_q), s.r[AF]);
  check("bc", CPU(regs)[set], s.r[BC]);
  check("de", CPU(regs)[set + 1], s.r[DE]);
  check("hl", CPU(regs)[set + 2], s.r[HL]);
  check("af'", CPU(af2_q), s.r[AF2]);
  check("bc'", CPU(regs)[4 - set], s.r[BC2]);
  check("de'", CPU(regs)[5 - set], s.r[DE2]);
  check("hl'", CPU(regs)[6 - set], s.r[HL2]);
  check("ix", CPU(regs)[8], s.r[IX]);
  check("iy", CPU(regs)[9], s.r[IY]);
  check("sp", CPU(regs)[10], s.r[SP]);
  check("i", CPU(i_q), s.i);
  check("r", CPU(r_q), s.refresh);
  check("im", CPU(im_q), s.im);
  check("iff1", CPU(iff1_q), s.interrupts);
  check("border", CORE(border_q), s.border);
  if (machine_big) {
    check("page", CORE(bank_q) | CORE(shadow_q) << 3 | CORE(rom_q) << 4 | CORE(locked_q) << 5, page);
  }
  if (machine_big && has_sound) {
    constexpr uint8_t kMask[16] = {0xFF, 15, 0xFF, 15, 0xFF, 15, 31, 0xFF, 31, 31, 31, 0xFF, 0xFF, 15, 0xFF, 0xFF};
    check("the sound chip's selection", CORE(u_ay__DOT__select_q), s.selected);
    for (int i = 0; i < 16; ++i) {
      const int got = CORE(u_ay__DOT__r_q)[i / 4] >> i % 4 * 8 & 0xFF;
      check("a register of the sound chip", got, s.sound[i] & kMask[i]);
    }
  }
  for (int b = 0; b < 8; ++b) {
    if (!file_big && b != 0 && b != 2 && b != 5) continue;
    if (std::memcmp(&memory[ZX_BANK(b)], s.banks[b].data(), 0x4000) != 0) {
      std::printf("bank %d is wrong\n", b);
      good = false;
    }
  }
  return good;
}

void snapshots() {
  for (int round = 0; round < 6; ++round) {
    // On a 48K, on a 128K, and one of a 48K on a 128K
    for (int kind = 0; kind < 3; ++kind) {
      const bool file_big = kind == 1, machine_big = kind != 0;
      State s = random_state();
      result(".sna", run(s, sna(s, file_big), machine_big, file_big, false));
      for (bool pack : {false, true}) {
        s = random_state();
        result(pack ? ".szx packed" : ".szx plain", run(s, szx(s, file_big, pack), machine_big, file_big, file_big));
      }
      for (int version = 1; version <= 3; ++version) {
        if (version == 1 && file_big) continue;
        for (bool pack : {false, true}) {
          s = random_state();
          char name[40];
          std::snprintf(name, sizeof(name), ".z80 version %d %s", version, pack ? "packed" : "plain");
          result(name, run(s, z80(s, version, file_big, pack), machine_big, file_big, file_big));
        }
      }
    }
  }
  // Files that it must refuse, or at least survive. The sanitizers of the compiler look for accesses outside.
  State s = random_state();
  Bytes memory(1 << 21, 0);
  result("a 128K's snapshot on a 48K",
         zx_read_snapshot(memory.data(), 0, sna(s, true).data(), sna(s, true).size()) == -ENOTSUP);
  for (int i = 0; i < 300; ++i) {
    Bytes file = i < 200 ? z80(s, 1 + i % 3, i % 2, true) : szx(s, i % 2, true);
    if (i >= 200) {
      for (int n = below(4); n > 0; --n) file[below(i % 3 ? 100 : static_cast<int>(file.size()))] = rng();
    }
    file.resize(below(static_cast<int>(file.size())));
    // The exact size, so that the sanitizer sees every byte after it
    const auto exact = std::make_unique<uint8_t[]>(file.size() + 1);
    std::memcpy(exact.get(), file.data(), file.size());
    if (zx_read_snapshot(memory.data(), 1, exact.get(), file.size()) == 0) {
      // Only when whole banks are missing at the end
      if (i % 3 == 0 && i < 200) result("a cut .z80 of version 1 is refused", file.size() > 100);
    }
  }
}

// One block as the hardware wants it
void block(Bytes& to, std::array<int, 7> head, int bits, const Bytes& data) {
  for (int v : head) add16(to, v);
  add16(to, static_cast<int>(data.size()));
  to.push_back(0);
  to.push_back(bits);
  append(to, data);
}

bool same_tape(const Bytes& file, const Bytes& want) {
  Bytes got(100'000, 0xAA);
  const int ret = zx_read_tape(got.data(), got.size(), file.data(), file.size());
  Bytes all = want;
  all.resize(want.size() + 18, 0);
  if (ret != 0) std::printf("error %d\n", ret);
  return ret == 0 && std::equal(all.begin(), all.end(), got.begin());
}

void tapes() {
  const Bytes header = {0x00, 1, 2, 3}, data = {0xFF, 9, 8, 7, 6};
  Bytes tap, want;
  add16(tap, 4);
  append(tap, header);
  add16(tap, 5);
  append(tap, data);
  block(want, {2168, 8063, 667, 735, 855, 1710, 1000}, 8, header);
  block(want, {2168, 3223, 667, 735, 855, 1710, 1000}, 8, data);
  result(".tap", same_tape(tap, want));
  result("no tape", same_tape({}, {}));

  Bytes tzx = {'Z', 'X', 'T', 'a', 'p', 'e', '!', 0x1A, 1, 20};
  want.clear();
  const Bytes start = tzx;
  append(tzx, {0x30, 2, 'h', 'i', 0x32, 3, 0, 1, 2, 3});
  append(tzx, {0x10, 0x20, 0x03, 5, 0});
  append(tzx, data);
  block(want, {2168, 3223, 667, 735, 855, 1710, 800}, 8, data);
  append(tzx, {0x11, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 3, 13, 14, 4, 0, 0});
  append(tzx, header);
  block(want, {0x201, 0xC0B, 0x403, 0x605, 0x807, 0xA09, 0xE0D}, 3, header);
  // Twice: a tone and three pulses
  append(tzx, {0x24, 2, 0, 0x12, 1, 2, 3, 4, 0x13, 3, 1, 0, 2, 0, 3, 0, 0x25});
  for (int i = 0; i < 2; ++i) {
    block(want, {0x201, 0x403, 0, 0, 0, 0, 0}, 8, {});
    block(want, {0, 0, 1, 2, 0, 0, 0}, 8, {});
    block(want, {0, 0, 3, 0, 0, 0, 0}, 8, {});
  }
  append(tzx, {0x21, 1, 'g', 0x14, 1, 2, 3, 4, 7, 5, 6, 5, 0, 0});
  append(tzx, data);
  append(tzx, {0x22, 0x20, 0x34, 0x12, 0x2A, 0, 0, 0, 0});
  block(want, {0, 0, 0, 0, 0x201, 0x403, 0x605}, 7, data);
  block(want, {0, 0, 0, 0, 0, 0, 0x1234}, 8, {});
  result(".tzx", same_tape(tzx, want));

  Bytes to(1000);
  Bytes unknown = start;
  append(unknown, {0x19, 0, 0, 0, 0});
  result("an unknown block", zx_read_tape(to.data(), to.size(), unknown.data(), unknown.size()) == -ENOTSUP);
  result("a tape that is too long", zx_read_tape(to.data(), 60, tap.data(), tap.size()) == -ENOSPC);
  bool survives = true;
  for (size_t n = 1; n < tzx.size(); ++n) {
    const auto exact = std::make_unique<uint8_t[]>(n);
    std::memcpy(exact.get(), tzx.data(), n);
    const int ret = zx_read_tape(to.data(), to.size(), exact.get(), n);
    survives &= ret == 0 || ret == -EINVAL;
  }
  result("a cut .tzx", survives);
}

}  // namespace

int main(int argc, char** argv) {
  rng.seed(argc > 1 ? std::atoi(argv[1]) : 1);
  tapes();
  snapshots();
  std::printf("RESULT %d of %d files\n", passed, tests);
  return passed == tests ? EXIT_SUCCESS : EXIT_FAILURE;
}
