// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Replays recorded instructions on the CPU: every bus cycle, register and byte of memory must be the same.
//
//   cpu_65xx <file.jsonl>...     from the SingleStepTests collection, one test per line
//   cpu_65xx +trace <file>...    random programs with interrupts, from the reset on. A line has the seed of the
//                                memory's contents, and then each cycle: write, IRQ, NMI, address, value.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "Vcpu_65xx.h"
#include "Vcpu_65xx___024root.h"
#include "verilated.h"

namespace {

#define REG(name) top->rootp->cpu_65xx__DOT__##name##_q

struct State {
  int a, p, pc, s, x, y;
  std::vector<std::pair<int, int>> ram;
};
struct Cycle {
  int addr, value;
  bool write;
};

// The files hold sorted keys and no spaces, so looking for "key": is enough.
int number(const std::string& text, const char* key) {
  const size_t at = text.find(key);
  if (at == std::string::npos) {
    std::fprintf(stderr, "no %s in a test\n", key);
    std::exit(EXIT_FAILURE);
  }
  return std::atoi(text.c_str() + at + std::strlen(key));
}

State state(const std::string& line, const char* name) {
  const size_t from = line.find(name);
  const std::string text = line.substr(from, line.find("\"y\":", from) + 9 - from);
  State s{number(text, "\"a\":"), number(text, "\"p\":"), number(text, "\"pc\":"), number(text, "\"s\":"),
          number(text, "\"x\":"), number(text, "\"y\":"), {}};
  const char* c = text.c_str() + text.find("\"ram\":[") + 7;
  while (*c == '[' || *c == ',') {
    char* end;
    c += *c == ',' ? 2 : 1;
    const int addr = static_cast<int>(std::strtol(c, &end, 10));
    const int value = static_cast<int>(std::strtol(end + 1, &end, 10));
    s.ram.emplace_back(addr, value);
    c = end + 1;
  }
  return s;
}

std::vector<Cycle> cycles(const std::string& line) {
  std::vector<Cycle> list;
  const char* c = line.c_str() + line.find("\"cycles\":[") + 10;
  while (*c == '[' || *c == ',') {
    char* end;
    c += *c == ',' ? 2 : 1;
    const int addr = static_cast<int>(std::strtol(c, &end, 10));
    const int value = static_cast<int>(std::strtol(end + 1, &end, 10));
    list.push_back({addr, value, end[2] == 'w'});
    c = std::strchr(end, ']') + 1;
  }
  return list;
}

uint32_t random_step(uint32_t& s) {
  s ^= s << 13;
  s ^= s >> 17;
  s ^= s << 5;
  return s;
}

int traces(Vcpu_65xx* top, int count, char** files) {
  long runs = 0, bad = 0, total = 0;
  std::vector<uint8_t> memory(0x10000);
  const auto clock = [&] {
    top->clk_i = 1;
    top->eval();
    top->clk_i = 0;
    top->eval();
  };
  for (int i = 0; i < count; ++i) {
    std::ifstream file(files[i]);
    std::string line;
    while (std::getline(file, line)) {
      const char* c = line.c_str();
      char* end;
      uint32_t seed = static_cast<uint32_t>(std::strtoul(c, &end, 16));
      for (auto& byte : memory) byte = static_cast<uint8_t>(random_step(seed) >> 8);
      top->ce_i = top->irq_i = top->nmi_i = 0;
      top->rdy_i = 1;
      top->rst_ni = 0;
      clock();
      top->rst_ni = 1;
      long cycle = 0;
      while (*end == ' ') {
        const uint32_t want = static_cast<uint32_t>(std::strtoul(end + 1, &end, 16));
        const bool write = want >> 26 & 1;
        // A CPU that is not ready still finishes its writes.
        while (std::rand() % 4 == 0) {
          top->ce_i = std::rand() & 1;
          top->rdy_i = 0;
          top->rdata_i = std::rand();
          top->eval();
          if (top->we_o) top->ce_i = 0;
          clock();
        }
        top->ce_i = 1;
        top->rdy_i = top->we_o ? std::rand() & 1 : 1;
        top->irq_i = want >> 25 & 1;
        top->nmi_i = want >> 24 & 1;
        top->eval();
        if (top->we_o) memory[top->addr_o] = top->wdata_o;
        top->rdata_i = memory[top->addr_o];
        top->eval();
        const uint32_t got = static_cast<uint32_t>(top->addr_o) << 8 | memory[top->addr_o];
        if (got != (want & 0xFFFFFF) || top->we_o != write) {
          if (++bad <= 5) {
            std::printf("FAIL %s: seed %lx, cycle %ld: %s %06x, not %s %06x\n", files[i],
                        std::strtoul(line.c_str(), nullptr, 16), cycle,
                        top->we_o ? "write" : "read", got, write ? "write" : "read", want & 0xFFFFFF);
          }
          break;
        }
        clock();
        ++cycle;
      }
      total += cycle;
      ++runs;
    }
  }
  std::printf("With interrupts: %ld of %ld programs, %ld cycles\n", runs - bad, runs, total);
  return bad == 0 && runs > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}

}  // namespace

int main(int argc, char** argv) {
  auto ctx = std::make_unique<VerilatedContext>();
  auto top = std::make_unique<Vcpu_65xx>(ctx.get());
  if (argc > 2 && std::strcmp(argv[1], "+trace") == 0) return traces(top.get(), argc - 2, argv + 2);
  std::vector<uint8_t> memory(0x10000);
  long tests = 0, bad = 0;
  const auto clock = [&] {
    top->clk_i = 1;
    top->eval();
    top->clk_i = 0;
    top->eval();
  };

  top->ce_i = 0;
  top->rdy_i = 1;
  top->rst_ni = 1;
  top->eval();
  top->rst_ni = 0;
  clock();
  top->rst_ni = 1;

  for (int i = 1; i < argc; ++i) {
    std::ifstream file(argv[i]);
    std::string line;
    long bad_here = 0;
    long tests_here = 0;
    while (std::getline(file, line)) {
      const State from = state(line, "\"initial\":"), to = state(line, "\"final\":");
      for (const auto& [addr, value] : from.ram) memory[addr] = static_cast<uint8_t>(value);
      REG(state) = 0;  // StFetch
      REG(take) = REG(rst) = REG(int) = REG(int_now) = REG(int_prev) = 0;
      REG(pc) = from.pc;
      REG(a) = from.a;
      REG(x) = from.x;
      REG(y) = from.y;
      REG(s) = from.s;
      REG(n) = from.p >> 7 & 1;
      REG(v) = from.p >> 6 & 1;
      REG(d) = from.p >> 3 & 1;
      REG(i) = from.p >> 2 & 1;
      REG(z) = from.p >> 1 & 1;
      REG(c) = from.p & 1;
      std::string why;
      char text[160];
      int n = 0;
      for (const Cycle& want : cycles(line)) {
        // Now and then the memory needs longer.
        top->ce_i = 0;
        for (int wait = std::rand() % 4 - 2; wait > 0; --wait) {
          top->rdata_i = std::rand();
          clock();
        }
        top->ce_i = 1;
        top->eval();
        if (top->we_o) memory[top->addr_o] = top->wdata_o;
        top->rdata_i = memory[top->addr_o];
        top->eval();
        if (why.empty() && (top->addr_o != want.addr || top->we_o != want.write || memory[top->addr_o] != want.value ||
                            top->sync_o != (n == 0))) {
          std::snprintf(text, sizeof(text), "cycle %d: %s %04x %02x, not %s %04x %02x", n + 1,
                        top->we_o ? "write" : "read", top->addr_o, memory[top->addr_o],
                        want.write ? "write" : "read", want.addr, want.value);
          why = text;
        }
        clock();
        ++n;
      }
      top->ce_i = 0;
      top->eval();
      const int p = REG(n) << 7 | REG(v) << 6 | REG(d) << 3 | REG(i) << 2 | REG(z) << 1 | REG(c);
      const bool jam = REG(state) == 30;
      if (why.empty() && (REG(a) != to.a || REG(x) != to.x || REG(y) != to.y || REG(s) != to.s ||
                          REG(pc) != to.pc || p != (to.p & 0xCF) || (!top->sync_o && !jam))) {
        std::snprintf(text, sizeof(text), "a %02x/%02x x %02x/%02x y %02x/%02x s %02x/%02x pc %04x/%04x p %02x/%02x",
                      REG(a), to.a, REG(x), to.x, REG(y), to.y, REG(s), to.s, REG(pc), to.pc, p, to.p & 0xCF);
        why = text;
      }
      for (const auto& [addr, value] : to.ram) {
        if (why.empty() && memory[addr] != value) why = "memory";
      }
      ++tests_here;
      if (!why.empty() && ++bad_here == 1) {
        std::printf("FAIL %s: %s: %s\n", argv[i], line.substr(line.find("\"name\":")).c_str(), why.c_str());
      }
      for (const auto& [addr, value] : from.ram) memory[addr] = 0;
      for (const auto& [addr, value] : to.ram) memory[addr] = 0;
    }
    if (tests_here == 0) {
      std::printf("FAIL %s: no tests\n", argv[i]);
      ++bad;
    }
    tests += tests_here;
    bad += bad_here;
  }
  std::printf("RESULT %ld of %ld instructions\n", tests - bad, tests);
  return bad == 0 && tests > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
