// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Replays recorded instructions on the Z80: the address of every T-state, every value, register and byte of memory must
// be the same.
//
//   cpu_z80 <file.jsonl>...     from the SingleStepTests collection, one test per line
//   cpu_z80 +trace <file>...    random programs with interrupts, from the reset on. A line has the seed of the memory's
//                               contents, and then each operation: INT, NMI, first, kind, T-states, address, value.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "Vcpu_z80.h"
#include "Vcpu_z80___024root.h"
#include "verilated.h"

namespace {

#define REG(name) top->rootp->cpu_z80__DOT__##name##_q
#define PAIR(i) top->rootp->cpu_z80__DOT__regs[i]

enum Op { kFetch, kRead, kWrite, kIn, kOut, kWork, kInt };
constexpr int kStart = 1;        // the state between two instructions
const char* const kNames[] = {"fetch", "read", "write", "in", "out", "work", "int"};

// One clock for each T-state
struct Step {
  int addr, value;
  bool write;
};

// The files hold sorted keys and no spaces, so looking for "key": is enough.
int number(const std::string& text, const char* key) {
  const size_t at = text.find(std::string("\"") + key + "\":");
  if (at == std::string::npos) {
    std::fprintf(stderr, "no %s in a test\n", key);
    std::exit(EXIT_FAILURE);
  }
  return std::atoi(text.c_str() + at + std::strlen(key) + 3);
}

std::vector<Step> list(const std::string& text, const char* key) {
  std::vector<Step> all;
  const size_t at = text.find(std::string("\"") + key + "\":[");
  if (at == std::string::npos) return all;
  const char* c = text.c_str() + at + std::strlen(key) + 4;
  while (*c == '[' || *c == ',') {
    char* end;
    c += *c == ',' ? 2 : 1;
    const int addr = static_cast<int>(std::strtol(c, &end, 10));
    const bool none = end[1] == 'n';
    const int value = none ? -1 : static_cast<int>(std::strtol(end + 1, &end, 10));
    const char* close = std::strchr(end + none, ']');
    all.push_back({addr, value, std::string(static_cast<const char*>(end), close).find('w') != std::string::npos});
    c = close + 1;
  }
  return all;
}

// The names of our values, in the order of values()
const char* const kState[] = {"a", "f", "b", "c", "d", "e", "h", "l", "af_", "bc_", "de_", "hl_", "ix", "iy",
                              "sp", "pc", "wz", "i", "r", "iff1", "iff2", "im", "q", "p", "ei"};
constexpr int kStates = 25;

std::vector<int> values(Vcpu_z80* top) {
  const int bank = REG(exx) * 4, other = 4 - bank;
  return {REG(a), REG(f), PAIR(bank) >> 8, PAIR(bank) & 255, PAIR(bank + 1) >> 8, PAIR(bank + 1) & 255,
          PAIR(bank + 2) >> 8, PAIR(bank + 2) & 255, REG(af2), PAIR(other), PAIR(other + 1), PAIR(other + 2),
          PAIR(8), PAIR(9), PAIR(10), REG(pc), PAIR(11), REG(i), REG(r), REG(iff1), REG(iff2), REG(im), REG(q),
          REG(ir_read), REG(ei)};
}

class Bus {
 public:
  explicit Bus(Vcpu_z80* cpu) : top(cpu), memory(0x10000) {}

  void clock() {
    top->clk_i = 1;
    top->eval();
    top->clk_i = 0;
    top->eval();
  }
  void reset() {
    top->start_i = top->ready_i = top->int_i = top->nmi_i = 0;
    top->rst_ni = 0;
    top->eval();
    clock();
    top->rst_ni = 1;
    while (!top->first_o) clock();
  }
  // To the next operation. False if the CPU waits for start_i instead, or never asks for one.
  bool wait() {
    top->eval();
    for (int i = 0; !top->valid_o && !top->first_o && i < 100; ++i) clock();
    return top->valid_o;
  }
  // Does it. Now and then, it takes longer.
  void finish(int input) {
    for (int n = std::rand() % 4 - 2; n > 0; --n) {
      top->rdata_i = std::rand();
      clock();
    }
    const int addr = top->addr_o;
    switch (top->op_o) {
      case kFetch:
      case kRead: value = memory[addr]; break;
      case kWrite: value = memory[addr] = top->wdata_o; break;
      case kOut: value = top->wdata_o; break;
      default: value = input;
    }
    top->rdata_i = value;
    top->ready_i = 1;
    clock();
    top->ready_i = 0;
  }

  Vcpu_z80* top;
  std::vector<uint8_t> memory;
  int value = 0;
};

// What random bytes have too rarely: interrupts on, their modes, HALT and so on. z80gen has the same list.
const std::vector<std::vector<uint8_t>> kPieces = {{0xFB},       {0xED, 0x56}, {0xED, 0x5E}, {0xED, 0x46},
                                                   {0xFB, 0x76}, {0xED, 0x57}, {0xED, 0x5F}, {0xED, 0x45},
                                                   {0xFB, 0xED, 0x4D}, {0xED, 0xB0}};

uint32_t random_step(uint32_t& s) {
  s ^= s << 13;
  s ^= s >> 17;
  s ^= s << 5;
  return s;
}

int traces(Bus& bus, int count, char** files) {
  Vcpu_z80* top = bus.top;
  long runs = 0, bad = 0, total = 0;
  for (int i = 0; i < count; ++i) {
    std::ifstream file(files[i]);
    std::string line;
    while (std::getline(file, line)) {
      char* end;
      uint32_t seed = static_cast<uint32_t>(std::strtoul(line.c_str(), &end, 16));
      for (auto& byte : bus.memory) byte = static_cast<uint8_t>(random_step(seed) >> 8);
      for (int k = 0; k < 6000; ++k) {
        size_t at = random_step(seed) >> 8 & 0xFFFF;
        for (const uint8_t byte : kPieces[(random_step(seed) >> 8) % kPieces.size()]) bus.memory[at++ & 0xFFFF] = byte;
      }
      bus.reset();
      long n = 0;
      while (*end == ' ') {
        // 33 INT, 32 NMI, 31 first, 30:28 kind, 27:24 T-states, 23:8 address, 7:0 value
        const uint64_t want = std::strtoull(end + 1, &end, 16);
        const bool first = want >> 31 & 1;
        bool start = top->first_o;
        if (first && start) {
          // The lines only count when the CPU starts.
          top->int_i = std::rand() & 1;
          top->nmi_i = std::rand() & 1;
          bus.clock();
          top->int_i = want >> 33 & 1;
          top->nmi_i = want >> 32 & 1;
          top->start_i = 1;
          bus.clock();
          top->start_i = 0;
        }
        const bool any = bus.wait();
        const uint32_t kind = want >> 28 & 7;
        const uint32_t got = top->op_o << 28 | top->len_o << 24 | static_cast<uint32_t>(top->addr_o) << 8;
        if (any && got == (want & 0x7FFFFF00)) bus.finish(want & 255);
        if (!any || start != first || got != (want & 0x7FFFFF00) ||
            (kind != kWork && bus.value != static_cast<int>(want & 255))) {
          if (++bad <= 5) {
            std::printf("FAIL %s: seed %lx, operation %ld: %s %d T %04x %02x, not %s %d T %04x %02x\n", files[i],
                        std::strtoul(line.c_str(), nullptr, 16), n, any ? kNames[top->op_o] : "no", top->len_o,
                        top->addr_o, bus.value, kNames[kind], static_cast<int>(want >> 24 & 15),
                        static_cast<int>(want >> 8 & 0xFFFF), static_cast<int>(want & 255));
          }
          break;
        }
        bus.wait();
        ++n;
      }
      total += n;
      ++runs;
    }
  }
  std::printf("With interrupts: %ld of %ld programs, %ld operations\n", runs - bad, runs, total);
  return bad == 0 && runs > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}

// The first difference, or nothing
std::string replay(Bus& bus, const std::string& line) {
  Vcpu_z80* top = bus.top;
  const std::string from = line.substr(line.find("\"initial\":")), to = line.substr(line.find("\"final\":"));
  const auto value = [&](const char* key) { return number(from, key); };
  const auto pair = [&](const char* high, const char* low) { return value(high) << 8 | value(low); };
  char text[160];
  for (const Step& at : list(from, "ram")) bus.memory[at.addr] = static_cast<uint8_t>(at.value);
  REG(state) = kStart;
  REG(exx) = std::rand() & 1;
  const int bank = REG(exx) * 4, other = 4 - bank;
  REG(a) = value("a");
  REG(f) = value("f");
  PAIR(bank) = pair("b", "c");
  PAIR(bank + 1) = pair("d", "e");
  PAIR(bank + 2) = pair("h", "l");
  REG(af2) = value("af_");
  PAIR(other) = value("bc_");
  PAIR(other + 1) = value("de_");
  PAIR(other + 2) = value("hl_");
  PAIR(8) = value("ix");
  PAIR(9) = value("iy");
  PAIR(10) = value("sp");
  PAIR(11) = value("wz");
  REG(pc) = value("pc");
  REG(i) = value("i");
  REG(r) = value("r");
  REG(iff1) = value("iff1");
  REG(iff2) = value("iff2");
  REG(im) = value("im");
  REG(q) = value("q");
  REG(ei) = value("ei");
  REG(ir_read) = value("p");
  REG(halted) = 0;

  const std::vector<Step> ports = list(line, "ports");
  size_t port = 0;
  std::vector<Step> got;
  top->start_i = 1;
  bus.clock();
  top->start_i = 0;
  while (bus.wait()) {
    const int op = top->op_o, addr = top->addr_o, refresh = top->refresh_o, length = top->len_o;
    if (op == kIn || op == kOut) {
      if (port == ports.size() || ports[port].addr != addr) return "a port that it should not use";
    }
    bus.finish(op == kIn ? ports[port].value : std::rand() & 255);
    if (op == kOut && ports[port].value != bus.value) return "a wrong value to a port";
    port += op == kIn || op == kOut;
    for (int t = 0; t < length; ++t) got.push_back({op == kFetch && t >= 2 ? refresh : addr, bus.value, op == kWrite || op == kOut});
    if (got.size() > 64) return "it does not end";
  }
  if (port != ports.size()) return "a port that it does not use";
  const std::vector<Step> want = list(line, "cycles");
  for (size_t t = 0; t < want.size() || t < got.size(); ++t) {
    if (t >= want.size() || t >= got.size()) {
      std::snprintf(text, sizeof(text), "%zu T-states, not %zu", got.size(), want.size());
      return text;
    }
    if (got[t].addr != want[t].addr || (want[t].write && (!got[t].write || got[t].value != want[t].value))) {
      std::snprintf(text, sizeof(text), "T-state %zu: %04x, not %04x", t, got[t].addr, want[t].addr);
      return text;
    }
  }
  const std::vector<int> now = values(top);
  std::string text_all;
  for (int i = 0; i < kStates; ++i) {
    if (now[i] != number(to, kState[i])) {
      std::snprintf(text, sizeof(text), "%s %x, not %x  ", kState[i], now[i], number(to, kState[i]));
      text_all += text;
    }
  }
  if (!text_all.empty()) return text_all;
  for (const Step& at : list(to, "ram")) {
    if (bus.memory[at.addr] != at.value) return "memory";
  }
  return "";
}

}  // namespace

int main(int argc, char** argv) {
  auto ctx = std::make_unique<VerilatedContext>();
  auto top = std::make_unique<Vcpu_z80>(ctx.get());
  Bus bus(top.get());
  if (argc > 2 && std::strcmp(argv[1], "+trace") == 0) return traces(bus, argc - 2, argv + 2);
  long tests = 0, bad = 0;
  bus.reset();
  for (int i = 1; i < argc; ++i) {
    std::ifstream file(argv[i]);
    std::string line;
    long bad_here = 0, tests_here = 0;
    while (std::getline(file, line)) {
      const std::string why = replay(bus, line);
      ++tests_here;
      if (!why.empty() && ++bad_here == 1) {
        const size_t name = line.find("\"name\":") + 7;
        std::printf("FAIL %s: %s: %s\n", argv[i], line.substr(name, line.find('"', name + 1) - name + 1).c_str(),
                    why.c_str());
      }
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
