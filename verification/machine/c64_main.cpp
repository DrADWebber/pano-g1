// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Runs programs on the Commodore 64 core and compares it with recordings of the emulator: registers, time, interrupts
// and a sum of the sound after an instruction, each picture, and the memory at the end.
//
//   c64 [+slow] <recording>...      +slow: the memory takes a random time for each access, or another port
//                                   uses the SDRAM as well
//
// verification/machine/c64gen/src/main.rs describes the recordings.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <memory>
#include <utility>
#include <vector>

// C64_SDRAM: with the cache and the picture's buffers on the SDRAM controller (c64_tb), and not only the core
#ifdef C64_SDRAM
#include "Vc64_tb.h"
#include "Vc64_tb___024root.h"
using Top = Vc64_tb;
#define CORE(name) top->rootp->c64_tb__DOT__u_core__DOT__##name
#define SIGNAL(name) CORE(name)
#else
#include "Vc64_core.h"
#include "Vc64_core___024root.h"
using Top = Vc64_core;
#define CORE(name) top->rootp->c64_core__DOT__##name
#define SIGNAL(name) top->name
#endif
#include "verilated.h"

namespace {

#define CPU(name) CORE(u_cpu__DOT__##name##_q)

constexpr int kWidth = 320, kHeight = 240;
constexpr int kColours[16] = {0x000, 0xFFF, 0x633, 0x7AA, 0x748, 0x584, 0x327, 0xBC7,
                              0x752, 0x430, 0x965, 0x444, 0x666, 0x9D8, 0x66B, 0x999};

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
  std::vector<uint8_t> memory_ = std::vector<uint8_t>(1 << 21, 0xFF);
  std::vector<int> picture_ = std::vector<int>(kWidth * kHeight, 0);
  long instructions_ = 0, frames_ = 0, clocks_ = 0;
  int frames_due_ = 0;
  int wait_ = 0;
  uint16_t sound_ = 0;
  bool sound_due_ = false;
  long loud_ = 0;
  const char* error_ = nullptr;
#ifdef C64_SDRAM
  std::vector<int> drawn_ = std::vector<int>(kWidth * kHeight, -1), complete_;
  int check_buffer_ = 0;       // clocks until the check, with the last data on its way
  long until_shown_ = 400'000;
#endif

  bool fail(const char* what) {
    std::printf("FAIL %s: %s, after %ld instructions, cycle %u, line %d.%d, pc %04x\n", name_, what, instructions_,
                top->time_o, CORE(u_vic__DOT__line_q), CORE(u_vic__DOT__cycle_q), CPU(pc));
    return false;
  }
  void clock();
  void poke(uint32_t at, const uint8_t* bytes, size_t n);
  bool settle();               // stop the machine, with everything in the memory
  void keys() {
    const uint8_t* r = rec.take(11);
    top->keys_i = dword(r) | static_cast<uint64_t>(dword(r + 4)) << 32;
    top->joy1_i = r[8];
    top->joy2_i = r[9];
    top->restore_i = r[10];
  }
};

void Run::clock() {
  top->clk_i = 0;
#ifdef C64_SDRAM
  auto& sdram = top->rootp->c64_tb__DOT__u_model__DOT__mem;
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
    const int x = SIGNAL(pix_x_o), y = SIGNAL(pix_y_o);
    if (x >= kWidth || y >= kHeight) {
      error_ = "a pixel outside the picture";
    } else {
      picture_[y * kWidth + x] = SIGNAL(pix_rgb_o);
#ifdef C64_SDRAM
      drawn_[y * kWidth + x] = SIGNAL(pix_rgb_o);
#endif
    }
  }
#ifdef C64_SDRAM
  // The last complete picture, as it is in the SDRAM
  if (check_buffer_ > 0 && top->written_o && --check_buffer_ == 0) {
    for (int i = 0; i < kWidth * kHeight; ++i) {
      const uint32_t at = static_cast<uint32_t>(top->drawn_o) << 18 | (i / kWidth) << 10 | (i % kWidth) << 1;
      const int got = sdram[at / 4] >> (at & 2) * 8 & 0xFFFF;
      if (complete_[i] >= 0 && got != complete_[i]) error_ = "wrong picture in the SDRAM";
    }
  }
  const bool other_done = top->other_ready_o;
#endif
  frames_due_ += top->frame_o && top->rst_ni;
  const uint32_t before = top->time_o;
  top->clk_i = 1;
  top->eval();
  // The sound chip is done when the CPU has its cycle.
  if (top->time_o != before) sound_due_ = true;
  if (sound_due_ && CORE(sid_idle)) {
    sound_due_ = false;
    sound_ = static_cast<uint16_t>(sound_ * 31 + top->audio_o);
    loud_ += top->audio_o != 0;
  }
  ++clocks_;
#ifdef C64_SDRAM
  if (other_done) top->other_i = 0;
  if (top->frame_o) {
    complete_ = drawn_;
    drawn_.assign(drawn_.size(), -1);
    check_buffer_ = 10;
  }
#endif
}

void Run::poke(uint32_t at, const uint8_t* bytes, size_t n) {
#ifdef C64_SDRAM
  auto& sdram = top->rootp->c64_tb__DOT__u_model__DOT__mem;
  for (size_t i = 0; i < n; ++i, ++at) {
    const int shift = (at & 3) * 8;
    sdram[at / 4] = (sdram[at / 4] & ~(0xFFu << shift)) | static_cast<uint32_t>(bytes[i]) << shift;
  }
#else
  std::memcpy(&memory_[at], bytes, n);
#endif
}

bool Run::settle() {
#ifdef C64_SDRAM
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
  int state = 0;
  uint32_t skip = 0;           // instructions without a record

  top->cart_i = word(rec.take(2));
  top->rst_ni = 0;
  top->hold_i = 0;
  top->unlimited_i = 1;
#ifdef C64_SDRAM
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

  while (true) {
    top->clk_i = 0;
    top->eval();
    // Between two instructions: a CPU cycle (state 3) is over, and the next one is the first of an instruction
    const int last_state = std::exchange(state, CORE(state_q));
    if (last_state == 3 && state == 0 && CPU(state) == 0) {
      if (top->time_o <= 7) {
        frames_due_ = 0;       // the reset
      } else {
        ++instructions_;
        const uint8_t* r;
        while (skip == 0 && rec.next() != 'I') {
          const int what = *rec.take(1);
          if (what == 'F') {
            r = rec.take(kWidth * kHeight / 2);
            if (frames_due_-- <= 0) return fail("no frame ended");
            ++frames_;
            if (progress && frames_ % 50 == 0) {
              std::printf("%s: %ld frames right\n", name_, frames_);
              std::fflush(stdout);
            }
            for (int i = 0; i < kWidth * kHeight; ++i) {
              const int want = kColours[r[i / 2] >> i % 2 * 4 & 15];
              if (picture_[i] != want) {
                std::printf("line %d, column %d: %03x, not %03x\n", i / kWidth + 31, i % kWidth, picture_[i], want);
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
          r = rec.take(15) + 1;
          const uint32_t p = CPU(n) << 7 | CPU(v) << 6 | CPU(d) << 3 | CPU(i) << 2 | CPU(z) << 1 | CPU(c);
          const uint32_t lines = CORE(irq) | CORE(nmi) << 1;
          const uint32_t got[] = {CPU(pc), top->time_o, CPU(a), CPU(x), CPU(y), CPU(s), p, lines, sound_};
          const uint32_t want[] = {word(r), dword(r + 2), r[6], r[7], r[8], r[9], r[10] & 0xCFu, r[11], word(r + 12)};
          const char* const names[] = {"pc", "time", "a", "x", "y", "s", "p", "interrupts", "sound"};
          for (int i = 0; i < 9; ++i) {
            // The stack pointer is not defined before the program sets it.
            if (got[i] != want[i] && !(i == 5 && instructions_ < 6)) {
              std::printf("%s %x, not %x\n", names[i], got[i], want[i]);
              return fail("wrong state");
            }
          }
          if (frames_due_ != 0) return fail("a frame ended too early");
        }
        // Whatever changes before the next instruction
        while (skip == 0 && (rec.next() == 'K' || rec.next() == 'P')) {
          if (*rec.take(1) == 'K') {
            keys();
          } else {
            r = rec.take(8);
            const uint32_t n = dword(r + 4);
            if (!settle()) return fail("the cache does not flush");
            poke(dword(r), rec.take(n), n);
            top->hold_i = 0;
#ifdef C64_SDRAM
            top->flush_i = 0;
#endif
          }
        }
        if (skip == 0 && rec.next() == 'E') break;
      }
    }
    clock();
    if (error_ != nullptr) return fail(error_);
    if (clocks_ > 4'000'000'000) return fail("no end");
  }

  const double per_cycle = static_cast<double>(clocks_) / top->time_o;
  if (!settle()) return fail("the cache does not flush");
#ifdef C64_SDRAM
  for (size_t i = 0; i < memory_.size(); i += 4) {
    std::memcpy(&memory_[i], &top->rootp->c64_tb__DOT__u_model__DOT__mem[i / 4], 4);
  }
#endif
  const uint8_t* ram = rec.take(0x10401) + 1;
  for (int i = 0; i < 0x10400; ++i) {
    const int got = i < 0x10000 ? memory_[i] : memory_[0x2D800 + i - 0x10000] & 15;
    if (got != ram[i]) {
      std::printf("address %04x: %02x, not %02x\n", i, got, ram[i]);
      return fail("wrong memory");
    }
  }
  total_frames += frames_;
  total_loud += loud_;
  std::printf("%s: %ld instructions, %ld frames, %.1f clocks per cycle (25.4 for full speed)\n", name_, instructions_,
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
