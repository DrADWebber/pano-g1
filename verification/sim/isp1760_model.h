// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Model of the ISP1760 USB host controller at its pins, written from its datasheet (Rev. 08), with the hub inside it, the USB2513
// hub behind that, and a memory stick. It carries out the transfer descriptors (PTDs) for control, bulk and interrupt
// transfers, and reports accesses and descriptors that the datasheet does not allow.
//
// Some packets are lost, and the chip repeats them. Now and then it does not raise an interrupt, and with an even seed it gives
// interrupt descriptors back when the device had no data. The real chip is known for the first, and its datasheet does not
// exclude the second.
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <random>
#include <string>

#include "usb_devices.h"

class UsbModel {
 public:
  struct Pins {
    bool rst_n, cs_n, rd_n, wr_n;
    uint32_t addr;  // from bit 1 on
    uint16_t data;
    bool scl, sda;
  };

  // The stick is pulled out at the clock "unplug", and comes back 0.2 s later.
  UsbModel(const std::string& stick, usb::Speed speed, unsigned seed, uint64_t unplug)
      : inner_(3, 0x04CC, 0x1760), outer_(3, 0x0424, 0x2513), random_(seed), gives_back_(seed % 2 == 0), unplug_(unplug) {
    if (!stick.empty()) {
      stick_ = std::make_unique<usb::MemoryStick>(stick, speed);
      outer_.plug(2, stick_.get());
    }
    chip_reset();
  }

  // A keyboard, and two gamepads. The first pad starts when the keyboard is done and has been pulled out, and the second
  // one when the first is done. Each waits 0.1 s, because the driver takes that long to notice a report whose interrupt the
  // chip has lost. Without the pause, it could see two devices change at the same time.
  void add_input() {
    keyboard_ = std::make_unique<usb::Keyboard>();
    xbox_ = std::make_unique<usb::XboxPad>();
    pad_ = std::make_unique<usb::HidPad>();
    outer_.plug(1, keyboard_.get());
    outer_.plug(2, xbox_.get());
    outer_.plug(3, pad_.get());
    keyboard_->start();
  }

  // A keyboard on which somebody holds these keys from now on, by their USB numbers
  void hold(const std::vector<uint8_t>& keys) {
    if (!typist_) {
      typist_ = std::make_unique<usb::Keyboard>(std::vector<usb::Bytes>());
      outer_.plug(1, typist_.get());
      typist_->start();
    }
    usb::Bytes report(8);
    size_t next = 2;
    for (const uint8_t key : keys) {
      if (key >= 0xE0) report[0] |= static_cast<uint8_t>(1 << (key - 0xE0));
      else if (next < 8) report[next++] = key;
    }
    typist_->add(report);
  }

  uint16_t data() const { return data_; }
  bool irq_n() const { return !((regs_[kMode] & 1) && (interrupt_ & regs_[kInterruptEnable])); }
  bool sda_low() const { return sda_low_; }
  bool save() const { return !stick_ || stick_->save(); }

  void step(const Pins& pins) {
    ++clock_;
    if (!pins.rst_n) {
      chip_reset();
      hub_reset();
      last_ = pins;
      return;
    }
    const bool reads = !pins.cs_n && !pins.rd_n, read = !last_.cs_n && !last_.rd_n;
    const bool writes = !pins.cs_n && !pins.wr_n, wrote = !last_.cs_n && !last_.wr_n;
    if (reads && writes) usb::error("read and write at the same time");
    if (reads && !read) data_ = read_half(pins.addr << 1);
    if (wrote && !writes) write_half(last_.addr << 1, last_.data);
    smbus(pins);
    last_ = pins;

    if (unplug_ != 0 && clock_ == unplug_) outer_.unplug(2);
    if (unplug_ != 0 && clock_ == unplug_ + 5'000'000) {
      stick_->reset();
      outer_.plug(2, stick_.get());
    }

    if (keyboard_ && keyboard_->finished()) {
      outer_.unplug(1);
      keyboard_.reset();
      wait_ = clock_ + 2'500'000;
    }
    if (xbox_ && !keyboard_ && clock_ >= wait_) xbox_->start();
    if (xbox_ && xbox_->finished()) {
      if (pad_wait_ == 0) pad_wait_ = clock_ + 2'500'000;
      if (clock_ >= pad_wait_) pad_->start();
    }

    if (!(regs_[kCommand] & 1)) return;
    if (clock_ % 64 == 0) inner_.step(clock_);
    if (clock_ % kMicroframe == 0) {
      ++microframe_;
      if (port_enabled_ && (regs_[kBufferStatus] & 2)) interrupts();
    }
    if (clock_ % 250 == 0 && port_enabled_ && (regs_[kBufferStatus] & 1)) bulk();
  }

 private:
  static constexpr uint64_t kMicroframe = 3125;
  static constexpr uint32_t kCommand = 0x20, kConfigFlag = 0x60, kPort = 0x64, kMode = 0x300, kChipId = 0x304,
                            kScratch = 0x308, kSwReset = 0x30C, kInterrupt = 0x310, kInterruptEnable = 0x314,
                            kBufferStatus = 0x334, kMemory = 0x33C, kPort1Control = 0x374;
  // Done maps; the skip map and the last PTD follow. In the memory: INT at 0x800, ATL at 0xC00
  static constexpr uint32_t kIntDone = 0x140, kAtlDone = 0x150;

  void chip_reset() {
    regs_.clear();
    for (uint32_t reg : {0x28u, 0x2Cu, 0x60u, 0x138u, 0x148u, 0x158u, 0x308u, 0x314u, 0x318u, 0x31Cu, 0x320u, 0x324u, 0x328u,
                         0x32Cu, 0x330u, 0x334u, 0x338u, 0x33Cu, 0x344u, 0x354u}) {
      regs_[reg] = 0;
    }
    regs_[kCommand] = 0x00080B00;
    regs_[0x24] = 0;
    regs_[0x134] = regs_[0x144] = regs_[0x154] = 0xFFFFFFFF;
    regs_[0x340] = 0xF;
    regs_[kPort1Control] = 0x00860086;
    regs_[kMode] = 0x100;  // a bus of 32 bits
    done_int_ = done_atl_ = interrupt_ = 0;
    port_power_ = port_enabled_ = port_reset_ = false;
    port_change_ = false;
    inner_.reset();
  }

  /////////
  // Bus //
  /////////

  uint16_t read_half(uint32_t addr) {
    const uint32_t low = addr & 0xFFFF;
    if (low >= 0x400) {
      const size_t bank = addr >> 16;
      if (!bank_set_[bank]) usb::error("memory is read without a start address");
      const uint32_t from = bank_addr_[bank];
      if (from >= 0x10000) {
        usb::error("read behind the memory");
        return 0;
      }
      bank_addr_[bank] = from + 2;
      return usb::le16(&memory_[from]);
    }
    if (regs_[kMode] & 0x100) usb::error("register 0x%03x is read before the bus has 16 bits", low);
    if (!(low & 2)) {
      latch_ = read_reg(low);
      latch_addr_ = low;
      return static_cast<uint16_t>(latch_);
    }
    if (latch_addr_ != low - 2) usb::error("the upper half of 0x%03x is read alone", low - 2);
    latch_addr_ = 1;
    return static_cast<uint16_t>(latch_ >> 16);
  }

  void write_half(uint32_t addr, uint16_t value) {
    const uint32_t low = addr & 0xFFFF;
    if (low >= 0x400) {
      if (regs_[kMode] & 0x100) usb::error("memory is written before the bus has 16 bits");
      memory_[low] = static_cast<uint8_t>(value);
      memory_[low + 1] = static_cast<uint8_t>(value >> 8);
      return;
    }
    if ((regs_[kMode] & 0x100) && low != kMode) usb::error("register 0x%03x is written before the bus has 16 bits", low);
    if (!(low & 2)) {
      if (low == kMode) regs_[kMode] = value;
      write_low_ = value;
      write_addr_ = low;
      return;
    }
    if (write_addr_ != low - 2) usb::error("the upper half of 0x%03x is written alone", low - 2);
    write_addr_ = 1;
    write_reg(low - 2, static_cast<uint32_t>(value) << 16 | write_low_);
  }

  uint32_t read_reg(uint32_t addr) {
    uint32_t value = 0;
    switch (addr) {
      case kIntDone: value = done_int_; done_int_ = 0; return value;
      case kAtlDone: value = done_atl_; done_atl_ = 0; return value;
      case kChipId: return 0x00011761;
      case kInterrupt: return interrupt_;
      case 0x2C: return microframe_ & 0x3FFF;
      case kPort:
        return (port_power_ ? 0x1000u | 1u | (port_change_ ? 2u : 0u) : 0u) | (port_enabled_ ? 4u : 0u) |
               (port_reset_ ? 0x100u : 0u);
      default: break;
    }
    if (!regs_.count(addr)) {
      usb::error("register 0x%03x is read", addr);
      return 0;
    }
    return regs_[addr];
  }

  void write_reg(uint32_t addr, uint32_t value) {
    switch (addr) {
      case kInterrupt: interrupt_ &= ~value; return;
      case kSwReset:
        if (value & 3) chip_reset();
        return;
      case kCommand:
        if ((value & ~3u) != 0x00080B00) usb::error("reserved bits of USBCMD are 0x%08x", value);
        if (value & 2) {
          inner_.reset();
          port_enabled_ = false;
          value = 0x00080B00;
        }
        regs_[addr] = value;
        return;
      case kPort:
        if (value & 0x000F2200) usb::error("PORTSC1 becomes 0x%08x", value);
        if (!port_power_ && (value & 0x1000)) port_change_ = true;
        port_power_ = value & 0x1000;
        if (value & 2) port_change_ = false;
        if (value & 0x100) {
          if (!port_reset_) reset_start_ = clock_;
          port_reset_ = true;
          port_enabled_ = false;
          inner_.reset();
        } else if (port_reset_) {
          if (clock_ - reset_start_ < 1'250'000) usb::error("the root port's reset is shorter than 50 ms");
          if (!(regs_[kConfigFlag] & 1) || !port_power_) usb::error("reset of a port that is not set up");
          port_reset_ = false;
          port_enabled_ = true;
        }
        return;
      case kMode:
        if (value & 0xFFFF7E98) usb::error("reserved bits of HW Mode Control are 0x%08x", value);
        regs_[addr] = value;
        return;
      case kMemory:
        bank_addr_[value >> 16 & 3] = value & 0xFFFF;
        bank_set_[value >> 16 & 3] = true;
        return;
      default: break;
    }
    if (!regs_.count(addr)) {
      usb::error("register 0x%03x is written", addr);
      return;
    }
    regs_[addr] = value;
  }

  ///////////////
  // Transfers //
  ///////////////

  struct Ptd {
    uint32_t at;
    std::array<uint32_t, 8> word;
  };

  Ptd load(uint32_t at) {
    Ptd ptd{at, {}};
    for (size_t i = 0; i < 8; ++i) ptd.word[i] = usb::le32(&memory_[at + 4 * i]);
    return ptd;
  }
  void store(const Ptd& ptd) {
    for (size_t i = 0; i < 8; ++i) std::memcpy(&memory_[ptd.at + 4 * i], &ptd.word[i], 4);
  }

  bool due(uint32_t done_reg, int index) {
    const uint32_t skip = regs_[done_reg + 4], last = regs_[done_reg + 8];
    return !(skip >> index & 1) && last != 0 && (1ull << index) <= last;
  }

  // What the chip does between two microframes, one transaction for each call
  void bulk() {
    for (int tries = 0; tries < 32; ++tries) {
      const int index = turn_;
      turn_ = (turn_ + 1) % 32;
      if (!due(kAtlDone, index)) continue;
      Ptd ptd = load(0xC00 + 32 * static_cast<uint32_t>(index));
      if (!(ptd.word[0] & 1)) continue;
      if ((ptd.word[1] >> 14 & 1) && random_() % 4 != 0) return;  // slower devices take longer
      run(ptd, false);
      finish(ptd, index, false);
      return;
    }
  }

  void interrupts() {
    const uint32_t now = microframe_ & 7, frame = microframe_ >> 3;
    for (int index = 0; index < 32; ++index) {
      if (!due(kIntDone, index)) continue;
      Ptd ptd = load(0x800 + 32 * static_cast<uint32_t>(index));
      if (!(ptd.word[0] & 1)) continue;
      const uint32_t rate = ptd.word[2] >> 3 & 31;
      const uint32_t starts = ptd.word[4] & 0xFF, completes = ptd.word[5] & 0xFF;
      uint32_t period = 1;
      while (period <= rate) period *= 2;
      if (starts == 0) usb::error("an interrupt PTD without a microframe");
      if (ptd.word[1] >> 14 & 1) {
        if ((starts & 0xF0) || (((ptd.word[1] >> 10 & 3) == 1) && !(completes & starts << 2))) {
          usb::error("splits in microframes 0x%02x and 0x%02x", starts, completes);
        }
      }
      if (frame % period != 0 || !(starts >> now & 1)) continue;
      run(ptd, true);
      finish(ptd, index, true);
    }
  }

  void run(Ptd& ptd, bool interrupt) {
    auto& w = ptd.word;
    const size_t total = w[0] >> 3 & 0x7FFF, packet = w[0] >> 18 & 0x7FF, done = w[3] & 0x7FFF;
    const uint32_t token = w[1] >> 10 & 3, type = w[1] >> 12 & 3, mult = w[0] >> 29 & 3;
    const int ep = static_cast<int>((w[1] & 7) << 1 | w[0] >> 31), address = w[1] >> 3 & 127;
    const uint32_t buffer = ((w[2] >> 8 & 0xFFFF) << 3) + 0x400;
    const bool split = w[1] >> 14 & 1;
    int toggle = w[3] >> 25 & 1;

    if (!(w[3] >> 31)) usb::error("a PTD with V but without A");
    if ((w[3] >> 23 & 3) == 0) usb::error("a PTD without tries");
    if ((interrupt ? 3u : ep == 0 ? 0u : 2u) != type) usb::error("a PTD of type %u for endpoint %d", type, ep);
    if (buffer < 0x1000 || buffer + total > 0x10000) usb::error("a PTD with data at 0x%x", buffer);
    if (packet == 0) usb::error("a PTD with empty packets");

    usb::Device* device = inner_.find(address);
    if (device) {
      if (split != (device->speed != usb::Speed::High)) usb::error("device %d: wrong kind of transaction", address);
      if (!split && mult != 1) usb::error("a PTD with Mult %u", mult);
      if (split) {
        auto* hub = dynamic_cast<usb::Hub*>(inner_.find(static_cast<int>(w[1] >> 25)));
        usb::Device* below = hub ? hub->at(w[1] >> 18 & 127) : nullptr;
        if (!below || !below->find(address)) usb::error("device %d is not behind this hub's port", address);
        if ((w[1] >> 16 & 3) != (device->speed == usb::Speed::Low ? 2u : 0u)) usb::error("wrong speed in a split");
      }
    }

    usb::Bytes data;
    usb::Answer answer = usb::Answer::None;
    size_t moved = 0;
    if (!device || random_() % 100 == 0) {  // no answer
    } else if (token == 1) {
      answer = device->in(ep, packet, toggle, data);
      if (answer == usb::Answer::Ack) {
        moved = data.size();
        if (moved > total - done) {
          w[3] |= 1u << 29 | 1u << 30;  // babble
          end(w);
          return;
        }
        std::copy(data.begin(), data.end(), memory_.begin() + static_cast<long>(buffer + done));
      }
    } else {
      moved = std::min(packet, total - done);
      const auto from = memory_.begin() + static_cast<long>(buffer + done);
      data.assign(from, from + static_cast<long>(moved));
      if (token == 2 && toggle != 0) usb::error("a setup packet with toggle 1");
      answer = token == 2 ? device->setup(data) : device->out(ep, toggle, data);
    }

    switch (answer) {
      case usb::Answer::Ack:
        toggle ^= 1;
        w[3] = (w[3] & ~(0x7FFFu | 1u << 25)) | static_cast<uint32_t>(done + moved) | static_cast<uint32_t>(toggle) << 25;
        if (done + moved == total || (token == 1 && moved < packet)) end(w);
        break;
      case usb::Answer::Stall:
        w[3] |= 1u << 30;
        end(w);
        break;
      case usb::Answer::None: {
        const uint32_t tries = (w[3] >> 23 & 3) - 1;
        w[3] = (w[3] & ~(3u << 23)) | tries << 23 | 1u << 28;
        if (tries == 0) {
          w[3] |= 1u << 30;
          end(w);
        }
        break;
      }
      case usb::Answer::Nak:
        if (interrupt && gives_back_ && random_() % 4 == 0) w[0] &= ~1u;  // given back, still active
        break;
    }
  }

  static void end(std::array<uint32_t, 8>& w) {
    w[0] &= ~1u;
    w[3] &= ~(1u << 31);
  }

  void finish(const Ptd& ptd, int index, bool interrupt) {
    store(ptd);
    if (ptd.word[0] & 1) return;
    (interrupt ? done_int_ : done_atl_) |= 1u << index;
    const uint32_t mask = regs_[interrupt ? 0x31C : 0x320];
    if ((mask >> index & 1) && random_() % 32 != 0) interrupt_ |= interrupt ? 0x80 : 0x100;
  }

  /////////////////////
  // The hub's SMBus //
  /////////////////////

  void hub_reset() {
    attached_ = false;
    inner_.unplug(1);
    active_ = sda_low_ = false;
  }

  void smbus(const Pins& pins) {
    if (last_.scl && pins.scl && last_.sda != pins.sda) {
      if (!pins.sda) {  // start
        bits_ = 0;
        message_.clear();
        active_ = starting_ = true;
      } else if (active_) {  // stop
        active_ = false;
        if (message_ == usb::Bytes{0x58, 0xFF, 1, 1}) {
          if (!attached_) inner_.plug(1, &outer_);
          attached_ = true;
        } else if (!message_.empty()) {
          usb::error("a message of %zu bytes for the hub", message_.size());
        }
      }
      return;
    }
    if (!active_) return;
    if (!last_.scl && pins.scl && bits_ < 8) shift_ = static_cast<uint8_t>(shift_ << 1 | pins.sda);
    if (last_.scl && !pins.scl) {
      if (starting_) {  // this edge is still part of the start
        starting_ = false;
        return;
      }
      ++bits_;
      if (bits_ == 8) {
        message_.push_back(shift_);
        sda_low_ = message_[0] == 0x58;
      } else if (bits_ == 9) {
        sda_low_ = false;
        bits_ = 0;
      }
    }
  }

  usb::Hub inner_, outer_;
  std::unique_ptr<usb::MemoryStick> stick_;
  std::unique_ptr<usb::Reporter> keyboard_, xbox_, pad_, typist_;
  uint64_t wait_ = 0, pad_wait_ = 0;
  std::minstd_rand random_;
  const bool gives_back_;
  const uint64_t unplug_;
  // By address
  struct Registers {
    std::array<uint32_t, 0x100> value{};
    std::array<bool, 0x100> known{};
    void clear() { *this = Registers(); }
    bool count(uint32_t addr) const { return known[addr / 4]; }
    uint32_t operator[](uint32_t addr) const { return value[addr / 4]; }
    uint32_t& operator[](uint32_t addr) {
      known[addr / 4] = true;
      return value[addr / 4];
    }
  };
  Registers regs_;
  std::array<uint8_t, 0x10002> memory_{};
  std::array<uint32_t, 4> bank_addr_{};
  std::array<bool, 4> bank_set_{};
  Pins last_{false, true, true, true, 0, 0, true, true};
  uint64_t clock_ = 0, reset_start_ = 0;
  uint32_t microframe_ = 0, latch_ = 0, latch_addr_ = 1, write_addr_ = 1, interrupt_ = 0, done_int_ = 0, done_atl_ = 0;
  uint16_t data_ = 0, write_low_ = 0;
  bool port_power_ = false, port_enabled_ = false, port_reset_ = false, port_change_ = false;
  int turn_ = 0;
  bool attached_ = false, active_ = false, sda_low_ = false, starting_ = false;
  int bits_ = 0;
  uint8_t shift_ = 0;
  usb::Bytes message_;
};
