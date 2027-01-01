// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Fast Verilator simulation of the CPU subsystem, for running firmware.
//
//   sim_soc +sdram=<file.hex> [+cycles=N] [+expect=TEXT] [+type=TEXT] [+tohost=ADDR]
//           [+stick=<image>] [+stick_speed=full] [+usb_seed=N] [+unplug=<clock>] [+usb_input] [+script=<file>]
//           [+baud_clocks=X] [+trace=<file.fst>] [+picture=<file.ppm>] [+sound=<file.wav>]
//
// The UART output goes to the terminal. With +expect, the run passes when that text appears and
// fails at the cycle limit. +type sends text to the UART after "ready" is printed. With +tohost,
// the run ends when the CPU writes to that address, as the official RISC-V tests do: 1 is a pass.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#include "Vpano_soc_sim.h"
#include "frame_file.h"
#include "isp1760_model.h"
#include "sound_file.h"
#include "uart_receiver.h"
#include "verilated.h"
#if VM_TRACE
#include "verilated_fst_c.h"
#endif
#if VM_COVERAGE
#include "verilated_cov.h"
#endif

namespace {

std::string plusarg(VerilatedContext& ctx, const std::string& name) {
  const std::string match = ctx.commandArgsPlusMatch((name + "=").c_str());
  return match.empty() ? "" : match.substr(name.size() + 2);
}

class UartSender {
 public:
  explicit UartSender(double clocks_per_bit) : clocks_per_bit_(clocks_per_bit) {}
  void send(const std::string& text) { queue_ += text; }

  bool step() {
    if (bits_left_ == 0) {
      if (queue_.empty()) return true;
      frame_ = (static_cast<uint8_t>(queue_[0]) << 1) | 0x600;  // start, data, two stop bits
      queue_.erase(0, 1);
      bits_left_ = 11;
      wait_ = clocks_per_bit_;
    }
    const bool line = frame_ & 1;
    wait_ -= 1.0;
    if (wait_ <= 0) {
      wait_ += clocks_per_bit_;
      frame_ >>= 1;
      --bits_left_;
    }
    return line;
  }

 private:
  double clocks_per_bit_;
  double wait_ = 0;
  unsigned frame_ = 0;
  int bits_left_ = 0;
  std::string queue_;
};

}  // namespace

// What a user does, one line for each step:
//   wait <text>       until the program has printed it, after what the last wait found
//   keys <hex> ...    holds these keys of the USB keyboard, and no others
//   ms <number>       time passes
// The simulation ends with the script.
class Script {
 public:
  Script(const std::string& file, UsbModel& usb) : usb_(usb) {
    if (file.empty()) return;
    std::ifstream in(file);
    for (std::string line; std::getline(in, line);) {
      if (!line.empty() && line[0] != '#') lines_.push_back(line);
    }
    if (lines_.empty()) std::fprintf(stderr, "[sim] nothing to do in %s\n", file.c_str());
    else usb_.hold({});
  }

  // Returns true at the end.
  bool step(const std::string& output) {
    if (clocks_ != 0) {
      --clocks_;
      return false;
    }
    // Most clocks bring nothing new.
    if (lines_.empty() || (waits_ && output.size() == size_)) return false;
    if (next_ == lines_.size()) return true;
    waits_ = false;
    std::istringstream line(lines_[next_]);
    std::string what;
    line >> what;
    if (what == "wait") {
      const std::string text = lines_[next_].substr(5);
      const size_t found = output.find(text, seen_);
      if (found == std::string::npos) {
        waits_ = true;
        size_ = output.size();
        return false;
      }
      seen_ = found + text.size();
    } else if (what == "keys") {
      std::vector<uint8_t> keys;
      for (std::string key; line >> key;) keys.push_back(static_cast<uint8_t>(std::stoul(key, nullptr, 16)));
      usb_.hold(keys);
    } else if (what == "ms") {
      line >> clocks_;
      clocks_ *= 25'000;
    }
    ++next_;
    return false;
  }

 private:
  UsbModel& usb_;
  std::vector<std::string> lines_;
  size_t next_ = 0, seen_ = 0, size_ = 0;
  uint64_t clocks_ = 0;
  bool waits_ = false;
};

int main(int argc, char** argv) {
  auto ctx = std::make_unique<VerilatedContext>();
  ctx->commandArgs(argc, argv);
#if VM_TRACE
  ctx->traceEverOn(true);
#endif
  auto top = std::make_unique<Vpano_soc_sim>(ctx.get());

  const std::string cycles_arg = plusarg(*ctx, "cycles");
  const std::string expect = plusarg(*ctx, "expect");
  const std::string typed = plusarg(*ctx, "type");
  const std::string tohost_arg = plusarg(*ctx, "tohost");
  const std::string baud_arg = plusarg(*ctx, "baud_clocks");
  const uint64_t max_cycles = cycles_arg.empty() ? 5'000'000 : std::stoull(cycles_arg);
  const bool use_tohost = !tohost_arg.empty();
  const uint32_t tohost = use_tohost ? std::stoul(tohost_arg, nullptr, 0) : 0;
  const double clocks_per_bit = baud_arg.empty() ? 25e6 / 115200 : std::stod(baud_arg);

#if VM_TRACE
  std::unique_ptr<VerilatedFstC> trace;
  if (const std::string file = plusarg(*ctx, "trace"); !file.empty()) {
    trace = std::make_unique<VerilatedFstC>();
    top->trace(trace.get(), 99);
    trace->open(file.c_str());
  }
#endif

  UartReceiver receiver(clocks_per_bit);
  const std::string picture = plusarg(*ctx, "picture");
  FrameFile frame;
  const std::string sound_name = plusarg(*ctx, "sound");
  SoundFile sound;
  const std::string stick = plusarg(*ctx, "stick");
  const std::string usb_seed = plusarg(*ctx, "usb_seed");
  const std::string unplug = plusarg(*ctx, "unplug");
  UsbModel usb(stick, plusarg(*ctx, "stick_speed") == "full" ? usb::Speed::Full : usb::Speed::High,
               usb_seed.empty() ? 1 : std::stoul(usb_seed), unplug.empty() ? 0 : std::stoull(unplug));
  if (ctx->commandArgsPlusMatch("usb_input")[0]) usb.add_input();
  const std::string script_file = plusarg(*ctx, "script");
  Script script(script_file, usb);
  UartSender sender(clocks_per_bit);
  std::string output;
  bool typed_sent = typed.empty();
  bool passed = expect.empty() && script_file.empty() && !use_tohost;
  uint64_t cycle = 0;

  top->clk_i = 0;
  top->rst_ni = 0;
  top->uart_rx_i = 1;
  top->gpio_i = 0;
  top->usb_irq_ni = 1;

  const auto half_cycle = [&](bool clk) {
    top->clk_i = clk;
    top->eval();
#if VM_TRACE
    if (trace) trace->dump(ctx->time());
#endif
    ctx->timeInc(20);
  };

  for (; cycle < max_cycles && !ctx->gotFinish(); ++cycle) {
    if (cycle == 10) top->rst_ni = 1;
    top->uart_rx_i = sender.step();
    half_cycle(true);
    usb.step({static_cast<bool>(top->usb_rst_no), static_cast<bool>(top->usb_cs_no), static_cast<bool>(top->usb_rd_no),
              static_cast<bool>(top->usb_wr_no), top->usb_addr_o, top->usb_data_o, static_cast<bool>(top->hub_scl_o),
              static_cast<bool>(top->hub_sda_o)});
    top->usb_data_i = usb.data();
    top->usb_irq_ni = usb.irq_n();
    top->hub_sda_low_i = usb.sda_low();
    half_cycle(false);
    if (!picture.empty()) frame.step(top->vga_rgb_o, top->vga_visible_o, top->vga_vsync_no);
    if (!sound_name.empty()) sound.step(top->sound_valid_o, top->sound_o);

    if (const int c = receiver.step(top->uart_tx_o); c >= 0) {
      std::putchar(c);
      std::fflush(stdout);
      output += static_cast<char>(c);
      if (!typed_sent && output.find("ready") != std::string::npos) {
        sender.send(typed);
        typed_sent = true;
      }
      if (!expect.empty() && output.find(expect) != std::string::npos) {
        passed = true;
        break;
      }
    }
    if (!script_file.empty() && script.step(output)) {
      passed = true;
      break;
    }
    if (use_tohost && top->dbus_write_o && top->dbus_addr_o == tohost) {
      passed = top->dbus_wdata_o == 1;
      if (!passed) {
        std::fprintf(stderr, "[sim] test %u failed\n", top->dbus_wdata_o >> 1);
      }
      break;
    }
  }

  passed = passed && receiver.errors == 0 && usb::errors() == 0;
  if (!stick.empty() && !usb.save()) passed = false;
  if (!picture.empty() && !frame.write(picture)) passed = false;
  if (!sound_name.empty() && !sound.write(sound_name)) passed = false;
  top->final();
#if VM_TRACE
  if (trace) trace->close();
#endif
#if VM_COVERAGE
  if (const std::string file = plusarg(*ctx, "coverage"); !file.empty()) {
    ctx->coveragep()->write(file.c_str());
  }
#endif
  std::fprintf(stderr, "\n[sim] %s after %llu cycles\n", passed ? "PASS" : "FAIL",
               static_cast<unsigned long long>(cycle));
  return passed ? EXIT_SUCCESS : EXIT_FAILURE;
}
