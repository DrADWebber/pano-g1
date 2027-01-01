// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Runs programs on the ZX Spectrum's core and compares it with recordings of the emulator: registers, time,
// interrupts and a sum of the sound after an instruction, each picture, and the memory at the end.
//
//   zx [+slow] <recording>...      +slow: the memory takes a random time for each access, or another port
//                                  uses the SDRAM as well
//
// verification/machine/zxgen/src/main.rs describes the recordings.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <iterator>
#include <memory>
#include <utility>
#include <vector>

// ZX_SDRAM: with the cache and the picture's buffers on the SDRAM controller (zx_tb), and not only the core
#ifdef ZX_SDRAM
#include "Vzx_tb.h"
#include "Vzx_tb___024root.h"
using Top = Vzx_tb;
#define CORE(name) top->rootp->zx_tb__DOT__u_core__DOT__##name
#define SIGNAL(name) CORE(name)
#else
#include "Vzx_core.h"
#include "Vzx_core___024root.h"
using Top = Vzx_core;
#define CORE(name) top->rootp->zx_core__DOT__##name
#define SIGNAL(name) top->name
#endif
#include "verilated.h"

namespace {

#define CPU(name) CORE(u_cpu__DOT__##name)

constexpr int kWidth = 320, kHeight = 240;
// 3 bright, 2 green, 1 red, 0 blue
int colour(int i) {
  const int on = i & 8 ? 15 : 13;
  return (i & 2 ? on << 8 : 0) | (i & 4 ? on << 4 : 0) | (i & 1 ? on : 0);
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

uint32_t word(const uint8_t* p) { return p[0] | p[1] << 8; }
uint32_t dword(const uint8_t* p) { return word(p) | word(p + 2) << 16; }

long total_frames = 0, total_loud = 0;

class Run {
 public:
  Run(VerilatedContext* ctx, const char* name, bool slow)
      : top(std::make_unique<Top>(ctx)), rec(name), name_(name), slow_(slow) {}

  bool go();

 private:
  std::unique_ptr<Top> top;
  Recording rec;
  const char* name_;
  bool slow_;
  std::vector<uint8_t> memory_ = std::vector<uint8_t>(1 << 21, 0);
  std::vector<int> picture_ = std::vector<int>(kWidth * kHeight, 0), complete_;
  long instructions_ = 0, frames_ = 0, clocks_ = 0;
  int frames_due_ = 0;
  int wait_ = 0;
  uint16_t sound_ = 0;
  long ticks_ = 0;             // of the sound unit
  bool summing_ = false;
  std::deque<std::pair<long, uint16_t>> sounds_;       // sums that are still to come, and after how many ticks
  long loud_ = 0;
  const char* error_ = nullptr;
#ifdef ZX_SDRAM
  std::vector<int> drawn_ = std::vector<int>(kWidth * kHeight, -1), written_;
  int check_buffer_ = 0;       // clocks until the check, with the last data on its way
  long until_shown_ = 400'000;
#endif

  bool fail(const char* what) {
    std::printf("FAIL %s: %s, after %ld instructions, cycle %u, row %d, pc %04x\n", name_, what, instructions_,
                top->time_o, CORE(u_ula__DOT__row_q), CPU(pc_q));
    return false;
  }
  void clock();
  void poke(uint32_t at, const uint8_t* bytes, size_t n);
  bool settle();               // stop the machine, with everything in the memory
  void keys() {
    const uint8_t* r = rec.take(9);
    top->keys_i = dword(r) | static_cast<uint64_t>(dword(r + 4)) << 32;
    top->joystick_i = r[8] & 31;
    top->play_i = r[8] >> 5 & 1;
    top->rewind_i = r[8] >> 6 & 1;
  }
};

void Run::clock() {
  top->clk_i = 0;
#ifdef ZX_SDRAM
  auto& sdram = top->rootp->zx_tb__DOT__u_model__DOT__mem;
  if (slow_ && !top->other_i && std::rand() % 40 == 0) {
    top->other_i = 1;
    top->other_addr_i = std::rand() & 0xFFFF;
  }
  top->shown_i = --until_shown_ == 0;
  if (until_shown_ == 0) until_shown_ = 416'800;
  top->eval();
#else
  top->mem_ready_i = 0;
  top->mem_rdata_i = std::rand();
  top->pix_ready_i = !slow_ || std::rand() % 4 != 0;
  top->eval();
  if (top->mem_valid_o) {
    if (wait_ == 0) {
      top->mem_ready_i = 1;
      if (top->mem_we_o) memory_[top->mem_addr_o] = top->mem_wdata_o;
      else top->mem_rdata_i = memory_[top->mem_addr_o];
      top->eval();
      wait_ = slow_ ? std::rand() % 8 == 0 ? std::rand() % 30 : std::rand() % 3 : 0;
    } else {
      --wait_;
    }
  }
#endif
  if (top->rst_ni && SIGNAL(pix_valid_o) && SIGNAL(pix_ready_i)) {
    const int x = SIGNAL(pix_x_o) , y = SIGNAL(pix_y_o);
    if (x < 0 || x >= kWidth || y >= kHeight) {
      error_ = "a pixel outside the picture";
    } else {
      picture_[y * kWidth + x] = SIGNAL(pix_rgb_o);
#ifdef ZX_SDRAM
      drawn_[y * kWidth + x] = SIGNAL(pix_rgb_o);
#endif
    }
  }
#ifdef ZX_SDRAM
  // The last complete picture, as it is in the SDRAM
  if (check_buffer_ > 0 && top->written_o && --check_buffer_ == 0) {
    for (int i = 0; i < kWidth * kHeight; ++i) {
      const uint32_t at = static_cast<uint32_t>(top->drawn_o) << 18 | (i / kWidth) << 10 | (i % kWidth) << 1;
      const int got = sdram[at / 4] >> (at & 2) * 8 & 0xFFFF;
      if (written_[i] >= 0 && got != written_[i]) error_ = "wrong picture in the SDRAM";
    }
  }
  const bool other_done = top->other_ready_o;
#endif
  if (top->frame_o && top->rst_ni) {
    ++frames_due_;
    complete_ = picture_;
  }
  top->clk_i = 1;
  top->eval();
  ++clocks_;
  // The sound unit has the sum of its channels and the speaker.
  const bool summing = CORE(u_ay__DOT__state_q) != 0;
  if (summing_ && !summing) {
    ++ticks_;
    sound_ = static_cast<uint16_t>(sound_ * 31 + top->audio_o);
    loud_ += top->audio_o != 0;
    while (!sounds_.empty() && sounds_.front().first <= ticks_) {
      if (sounds_.front().first < ticks_ || sounds_.front().second != sound_) error_ = "wrong sound";
      sounds_.pop_front();
    }
  }
  summing_ = summing;
#ifdef ZX_SDRAM
  if (other_done) top->other_i = 0;
  if (top->frame_o) {
    written_ = drawn_;
    drawn_.assign(drawn_.size(), -1);
    check_buffer_ = 10;
  }
#endif
}

void Run::poke(uint32_t at, const uint8_t* bytes, size_t n) {
#ifdef ZX_SDRAM
  auto& sdram = top->rootp->zx_tb__DOT__u_model__DOT__mem;
  for (size_t i = 0; i < n; ++i, ++at) {
    const int shift = (at & 3) * 8;
    sdram[at / 4] = (sdram[at / 4] & ~(0xFFu << shift)) | static_cast<uint32_t>(bytes[i]) << shift;
  }
#else
  std::memcpy(&memory_[at], bytes, n);
#endif
}

bool Run::settle() {
#ifdef ZX_SDRAM
  top->hold_i = 1;
  top->flush_i = 1;
  for (int i = 0; !top->flushed_o; ++i) {
    if (i > 100'000) return false;
    clock();
  }
  for (int i = 0; i < 20; ++i) clock();
#endif
  return true;
}

bool Run::go() {
  const bool progress = std::getenv("PROGRESS") != nullptr;
  uint32_t skip = 0;           // instructions without a record

  top->cart_i = word(rec.take(2));
  top->rst_ni = 0;
  top->hold_i = 0;
  top->unlimited_i = 1;
#ifdef ZX_SDRAM
  top->flush_i = 0;
  top->other_i = 0;
#else
  top->host_valid_i = 0;
#endif
  clock();
  for (int what; (what = *rec.take(1)) != 'S';) {
    if (what == 'P') {
      const uint8_t* r = rec.take(8);
      const uint32_t n = dword(r + 4);
      poke(dword(r), rec.take(n), n);
    } else if (what == 'K') {
      keys();
    } else {
      return fail("a damaged recording");
    }
  }
  top->rst_ni = 1;
  clocks_ = 0;

  for (bool first = true;;) {
    top->clk_i = 0;
    top->eval();
    // The CPU looks at its interrupts in this clock, and then begins the next instruction.
    if (CPU(state_q) == 1) {
      if (!first) {
        ++instructions_;
        const uint8_t* r;
        while (skip == 0 && rec.next() != 'I') {
          const int what = *rec.take(1);
          if (what == 'F') {
            r = rec.take(kWidth * kHeight);
            if (frames_due_-- <= 0) return fail("no frame ended");
            ++frames_;
            if (progress && frames_ % 50 == 0) {
              std::printf("%s: %ld frames right\n", name_, frames_);
              std::fflush(stdout);
            }
            for (int i = 0; i < kWidth * kHeight; ++i) {
              if (complete_[i] != colour(r[i])) {
                std::printf("frame %ld, line %d, column %d: %03x, not colour %02x\n", frames_, i / kWidth, i % kWidth,
                            complete_[i], r[i]);
                return fail("wrong picture");
              }
            }
          } else if (what == 'N') {
            skip = dword(rec.take(4));
          } else {
            return fail("a damaged recording");
          }
        }
        if (skip > 0) {
          --skip;
        } else {
          r = rec.take(24) + 1;
          const int set = CPU(exx_q) * 4;
          const uint32_t got[] = {CPU(pc_q),     top->time_o,       static_cast<uint32_t>(CPU(a_q)) << 8 | CPU(f_q),
                                  CPU(regs)[set], CPU(regs)[set + 1], CPU(regs)[set + 2], CPU(regs)[8],
                                  CPU(regs)[9],   CPU(regs)[10],      CORE(irq)};
          const uint32_t want[] = {word(r),      dword(r + 2), word(r + 6),  word(r + 8),  word(r + 10),
                                   word(r + 12), word(r + 14), word(r + 16), word(r + 18), r[20]};
          const char* const names[] = {"pc", "time", "af", "bc", "de", "hl", "ix", "iy", "sp", "interrupt"};
          for (int i = 0; i < 10; ++i) {
            if (got[i] != want[i]) {
              std::printf("%s %x, not %x\n", names[i], got[i], want[i]);
              return fail("wrong state");
            }
          }
          if (frames_due_ != 0) return fail("a frame ended too early");
          // The sound unit may still be at work.
          if (const long ticks = top->time_o / 16; ticks > ticks_) sounds_.emplace_back(ticks, word(r + 21));
          else if (sound_ != word(r + 21)) return fail("wrong sound");
        }
        // Whatever changes before the next instruction
        while (skip == 0 && rec.next() == 'K') {
          rec.take(1);
          keys();
        }
        if (skip == 0 && rec.next() == 'E') break;
      }
      first = false;
    }
    clock();
    if (error_ != nullptr) return fail(error_);
    if (clocks_ > 4'000'000'000) return fail("no end");
  }

  const double per_cycle = static_cast<double>(clocks_) / top->time_o;
  if (!settle()) return fail("the cache does not flush");
#ifdef ZX_SDRAM
  for (size_t i = 0; i < memory_.size(); i += 4) {
    std::memcpy(&memory_[i], &top->rootp->zx_tb__DOT__u_model__DOT__mem[i / 4], 4);
  }
#endif
  rec.take(1);
  constexpr int kRam = 0x20000;
  const uint8_t* want = rec.take(kRam);
  for (int i = 0; i < kRam; ++i) {
    if (memory_[kRam + i] != want[i]) {
      std::printf("address %05x: %02x, not %02x\n", kRam + i, memory_[kRam + i], want[i]);
      return fail("wrong memory");
    }
  }
  total_frames += frames_;
  total_loud += loud_;
  std::printf("%s: %ld instructions, %ld frames, %.2f clocks per T-state (7.05 for full speed)\n", name_, instructions_,
              frames_, per_cycle);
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
      passed += Run(ctx.get(), argv[i], slow).go();
    }
  }
  if (total_frames == 0 || total_loud == 0) {
    std::printf("FAIL nothing seen or heard\n");
    passed = 0;
  }
  std::printf("RESULT %d of %d programs\n", passed, tests);
  return passed == tests && tests > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
