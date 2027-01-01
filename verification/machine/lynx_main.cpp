// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Runs programs on the Lynx core and compares it with recordings of the emulator: registers, time and pending
// interrupts after every instruction, each frame of the picture, the sound, and the RAM at the end.
//
//   lynx [+slow] <recording>...     +slow: the memory takes a random time for each access, or another port
//                                   uses the SDRAM as well

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <memory>
#include <vector>

// LYNX_SDRAM: with the cache and the picture's buffers on the SDRAM controller (lynx_tb), and not only the core
#ifdef LYNX_SDRAM
#include "Vlynx_tb.h"
#include "Vlynx_tb___024root.h"
using Top = Vlynx_tb;
#define CORE(name) top->rootp->lynx_tb__DOT__u_core__DOT__##name
#define SIGNAL(name) CORE(name)
#else
#include "Vlynx_core.h"
#include "Vlynx_core___024root.h"
using Top = Vlynx_core;
#define CORE(name) top->rootp->lynx_core__DOT__##name
#define SIGNAL(name) top->name
#endif
#include "verilated.h"

namespace {

#define CPU(name) CORE(u_cpu__DOT__##name##_q)

// The emulator shows a fixed set of 240 colours: 6 of red, 8 of green and 5 of blue.
uint8_t nearest(int rgb) {
  const auto level = [](int v, int n) { return (v * (n - 1) * 2 + 15) / 30; };
  return static_cast<uint8_t>(level(rgb >> 8, 6) * 40 + level(rgb >> 4 & 15, 8) * 5 + level(rgb & 15, 5));
}

class Recording {
 public:
  explicit Recording(const char* name) {
    std::ifstream file(name, std::ios::binary);
    data_.assign(std::istreambuf_iterator<char>(file), {});
  }
  const uint8_t* take(size_t n) {
    if (at_ + n > data_.size()) {
      std::printf("FAIL the recording is too short\n");
      std::exit(EXIT_FAILURE);
    }
    at_ += n;
    return &data_[at_ - n];
  }

  int next() const { return at_ < data_.size() ? data_[at_] : -1; }

 private:
  std::vector<uint8_t> data_;
  size_t at_ = 0;
};

int word(const uint8_t* p) { return p[0] | p[1] << 8; }

long total_frames = 0, total_loud = 0;

bool run(VerilatedContext* ctx, const char* name, bool slow) {
  auto top = std::make_unique<Top>(ctx);
  Recording rec(name);
  std::vector<uint8_t> memory(1 << 21, 0xFF);
  std::memcpy(&memory[0], rec.take(0x10000), 0x10000);
  std::memcpy(&memory[0x1FE00], rec.take(512), 512);
  uint32_t random;                       // the cartridge comes from these 4 bytes, or it follows them
  std::memcpy(&random, rec.take(4), 4);
  int page_bits = 0x99;
  if (random == 0) {
    page_bits = *rec.take(1);
    std::memcpy(&memory[0x100000], rec.take(0x100000), 0x100000);
  } else for (int i = 0; i < 0x40000; ++i) {
    random = random * 1664525 + 1013904223;
    memory[(i < 0x20000 ? 0x100000 : 0x160000) + i] = static_cast<uint8_t>(random >> 24);
  }
  const uint8_t* input = rec.take(2);

  std::vector<uint8_t> picture(160 * 102);
  std::vector<int> want_sound, sound;
  int64_t acc[2] = {0, 0};
  int64_t now = 0, samples = 0;
  long instructions = 0, frames = 0, clocks = 0;
  int wait = 0;
  const bool progress = std::getenv("PROGRESS") != nullptr;
  const bool profile = std::getenv("PROFILE") != nullptr;
  long spent[64] = {};
  bool frame_due = false;
  uint32_t skip = 0;          // instructions without a record
  int before_first = 2;       // the start of the reset, and its end

  top->rst_ni = 0;
  top->hold_i = 0;
  top->unlimited_i = 1;
  top->page_bits_i = page_bits;
  top->joystick_i = input[0];
  top->switches_i = input[1];
#ifdef LYNX_SDRAM
  auto& sdram = top->rootp->lynx_tb__DOT__u_model__DOT__mem;
  std::vector<int> drawn(160 * 102, -1), complete;       // what this frame has drawn, and the last one
  int check_buffer = 0;                                  // clocks until the check, with the last data on its way
  long until_shown = 400'000;
  top->flush_i = 0;
  top->other_i = 0;
  top->shown_i = 0;
#else
  top->host_valid_i = 0;
  top->pix_ready_i = 1;
#endif
  top->clk_i = 0;
  top->eval();
  top->clk_i = 1;
  top->eval();
  top->rst_ni = 1;
#ifdef LYNX_SDRAM
  for (size_t i = 0; i < memory.size(); i += 4) std::memcpy(&sdram[i / 4], &memory[i], 4);
#endif

  const auto fail = [&](const char* what) {
    std::printf("FAIL %s: %s, after %ld instructions, tick %ld, pc %04x\n", name, what, instructions,
                static_cast<long>(now), CPU(pc));
    return false;
  };

  while (true) {
    top->clk_i = 0;
#ifdef LYNX_SDRAM
    // One request in 50 clocks: more than the display's 1 in 160 and a busy CPU
    if (slow && !top->other_i && std::rand() % 40 == 0) {
      top->other_i = 1;
      top->other_addr_i = std::rand() & 0xFFFF;
    }
    top->shown_i = --until_shown == 0;
    if (until_shown == 0) until_shown = 416'800;
#else
    top->mem_ready_i = 0;
    top->mem_rdata_i = std::rand();
    top->pix_ready_i = !slow || std::rand() % 4 != 0;
#endif
    top->eval();

    // Between two instructions
    if (CORE(state_q) == 0 && CPU(state) == 0 && !CORE(mikey_busy)) {
      if (before_first > 0) {
        --before_first;
      } else {
        ++instructions;
        const uint8_t* r;
        while (skip == 0 && *(r = rec.take(1)) != 'I') {
          if (*r == 'A') {
            r = rec.take(4);
            want_sound.push_back(static_cast<int16_t>(word(r)));
            want_sound.push_back(static_cast<int16_t>(word(r + 2)));
          } else if (*r == 'F') {
            r = rec.take(160 * 102);
            if (!frame_due) return fail("no frame ended");
            frame_due = false;
            ++frames;
            if (progress && frames % 60 == 0) {
              std::printf("%s: %ld frames right, %.1f s\n", name, frames, static_cast<double>(now) / 16e6);
              std::fflush(stdout);
            }
            for (int i = 0; i < 160 * 102; ++i) {
              if (picture[i] != r[i]) {
                std::printf("line %d, column %d: %02x, not %02x\n", i / 160, i % 160, picture[i], r[i]);
                return fail("wrong picture");
              }
            }
          } else if (*r == 'N') {
            std::memcpy(&skip, rec.take(4), 4);
          } else {
            return fail("a damaged recording");
          }
        }
        if (skip > 0) {
          --skip;
        } else {
          r = rec.take(12);
          const int p = CPU(n) << 7 | CPU(v) << 6 | CPU(d) << 3 | CPU(i) << 2 | CPU(z) << 1 | CPU(c);
          const int got[] = {CPU(pc), static_cast<int>(top->time_o), CPU(a), CPU(x), CPU(y), CPU(s), p,
                             CORE(u_mikey__DOT__status_q)};
          const int want[] = {word(r), word(r + 2) | word(r + 4) << 16, r[6], r[7], r[8], r[9], r[10] & 0xCF, r[11]};
          const char* const names[] = {"pc", "time", "a", "x", "y", "s", "p", "interrupts"};
          for (int i = 0; i < 8; ++i) {
            // The stack pointer is not defined before the program sets it.
            if (got[i] != want[i] && !(i == 5 && instructions < 5)) {
              std::printf("%s %x, not %x\n", names[i], got[i], want[i]);
              return fail("wrong state");
            }
          }
          if (frame_due) return fail("a frame ended too early");
        }
        // The keys change before the next instruction.
        while (skip == 0 && rec.next() == 'J') {
          r = rec.take(3);
          top->joystick_i = r[1];
          top->switches_i = r[2];
        }
        if (skip == 0 && rec.next() == 'E') break;
      }
    }

#ifndef LYNX_SDRAM
    if (top->mem_valid_o) {
      if (wait == 0) {
        top->mem_ready_i = 1;
        if (top->mem_we_o) memory[top->mem_addr_o] = top->mem_wdata_o;
        else top->mem_rdata_i = memory[top->mem_addr_o];
        top->eval();
        wait = slow ? std::rand() % 8 == 0 ? std::rand() % 30 : std::rand() % 3 : 0;
      } else {
        --wait;
      }
    }
#endif
    if (SIGNAL(pix_valid_o) && SIGNAL(pix_ready_i)) {
      const int at = SIGNAL(pix_y_o) * 160 + SIGNAL(pix_x_o);
      if (SIGNAL(pix_x_o) >= 160 || SIGNAL(pix_y_o) >= 102) return fail("a pixel outside the picture");
      picture[at] = nearest(SIGNAL(pix_rgb_o));
#ifdef LYNX_SDRAM
      drawn[at] = SIGNAL(pix_rgb_o);
#endif
    }
#ifdef LYNX_SDRAM
    // The last complete picture, as it is in the SDRAM
    if (check_buffer > 0 && top->written_o && --check_buffer == 0) {
      for (int i = 0; i < 160 * 102; ++i) {
        const uint32_t at = static_cast<uint32_t>(top->drawn_o) << 18 | (i / 160) << 10 | (i % 160) << 1;
        const int got = sdram[at / 4] >> (at & 2) * 8 & 0xFFFF;
        if (complete[i] >= 0 && got != complete[i]) {
          std::printf("line %d, column %d: %03x, not %03x\n", i / 160, i % 160, got, complete[i]);
          return fail("wrong picture in the SDRAM");
        }
      }
    }
    const bool other_done = top->other_ready_o;
#endif

    const uint32_t before = CORE(u_mikey__DOT__now_q);
    const int level[2] = {static_cast<int>(top->audio_l_o << 21) >> 21, static_cast<int>(top->audio_r_o << 21) >> 21};
    top->clk_i = 1;
    top->eval();
    ++clocks;
#ifdef LYNX_SDRAM
    if (other_done) top->other_i = 0;
    if (top->frame_o) {
      complete = drawn;
      drawn.assign(drawn.size(), -1);
      check_buffer = 10;
    }
#endif
    if (profile) ++spent[CORE(state_q) == 3 ? 16 + CORE(u_suzy__DOT__state_q) : CORE(mikey_busy) ? 8 + CORE(u_mikey__DOT__state_q) : CORE(state_q)];
    frame_due |= top->frame_o;
    // The sound at 48 kHz: the average over 333 or 334 ticks
    for (uint32_t d = (CORE(u_mikey__DOT__now_q) - before) & 0x7FFFF; d > 0; --d) {
      acc[0] += level[0];
      acc[1] += level[1];
      if (++now == (samples + 1) * 1000 / 3) {
        const int64_t span = now - samples * 1000 / 3;
        for (auto& a : acc) {
          sound.push_back(static_cast<int>(a * 60 / span));
          a = 0;
        }
        ++samples;
      }
    }
    if (clocks > 4'000'000'000) return fail("no end");
  }

#ifdef LYNX_SDRAM
  top->hold_i = 1;
  top->flush_i = 1;
  for (int i = 0; !top->flushed_o; ++i) {
    if (i > 100'000) return fail("the cache does not flush");
    top->clk_i = 0;
    top->eval();
    top->clk_i = 1;
    top->eval();
  }
  for (int i = 0; i < 20; ++i) {
    top->clk_i = 0;
    top->eval();
    top->clk_i = 1;
    top->eval();
  }
  for (size_t i = 0; i < memory.size(); i += 4) std::memcpy(&memory[i], &sdram[i / 4], 4);
#endif
  const uint8_t* ram = rec.take(0x10001) + 1;
  for (int i = 0; i < 0x10000; ++i) {
    if (memory[i] != ram[i]) {
      std::printf("address %04x: %02x, not %02x\n", i, memory[i], ram[i]);
      return fail("wrong memory");
    }
  }
  int loud = 0;
  for (size_t i = 0; i < want_sound.size(); ++i) {
    if (i >= sound.size() || sound[i] != want_sound[i]) {
      std::printf("sample %zu: %d, not %d\n", i / 2, i < sound.size() ? sound[i] : -1, want_sound[i]);
      return fail("wrong sound");
    }
    loud += want_sound[i] != 0;
  }
  total_frames += frames;
  total_loud += loud;
  std::printf("%s: %ld instructions, %ld frames, %zu samples, %.2f clocks per tick (1.56 for full speed)\n", name,
              instructions, frames, want_sound.size() / 2, static_cast<double>(clocks) / static_cast<double>(now));
  for (int i = 0; profile && i < 64; ++i) {
    if (spent[i] * 100 > clocks) std::printf("  state %d: %.1f %%\n", i, 100.0 * static_cast<double>(spent[i]) / static_cast<double>(clocks));
  }
  return true;
}

}  // namespace

int main(int argc, char** argv) {
  auto ctx = std::make_unique<VerilatedContext>();
  ctx->commandArgs(argc, argv);
  bool slow = false;
  int tests = 0, passed = 0;
  for (int i = 1; i < argc; ++i) {
    if (std::strcmp(argv[i], "+slow") == 0) {
      slow = true;
    } else {
      ++tests;
      passed += run(ctx.get(), argv[i], slow);
    }
  }
  if (total_frames == 0 || total_loud == 0) {
    std::printf("FAIL nothing seen or heard\n");
    passed = 0;
  }
  std::printf("RESULT %d of %d programs\n", passed, tests);
  return passed == tests && tests > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
