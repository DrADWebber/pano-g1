// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// USB devices for the model of the USB host controller: hubs and a memory stick. They check what the host does, and
// report what a real device would not accept.
#pragma once

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <memory>
#include <random>
#include <string>
#include <utility>
#include <vector>

namespace usb {

using Bytes = std::vector<uint8_t>;

enum class Speed { Low, Full, High };
enum class Answer { Ack, Nak, Stall, None };

inline int& errors() {
  static int count = 0;
  return count;
}

template <typename... Args>
void error(const char* format, Args... args) {
  if (++errors() > 20) return;
  char text[200];
  if constexpr (sizeof...(args) == 0) std::snprintf(text, sizeof(text), "%s", format);
  else std::snprintf(text, sizeof(text), format, args...);
  std::fprintf(stderr, "[usb] error: %s\n", text);
}

inline uint16_t le16(const uint8_t* p) { return static_cast<uint16_t>(p[0] | p[1] << 8); }
inline uint32_t le32(const uint8_t* p) { return le16(p) | static_cast<uint32_t>(le16(p + 2)) << 16; }
inline uint32_t be32(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) << 24 | static_cast<uint32_t>(p[1]) << 16 | p[2] << 8 | p[3];
}

class Device {
 public:
  explicit Device(Speed speed) : speed(speed) {}
  virtual ~Device() = default;

  const Speed speed;
  int address = 0;

  virtual void reset() {
    address = new_address_ = 0;
    configured_ = false;
    toggles_[0] = toggles_[1] = halts_[0] = halts_[1] = 0;
    stage_ = Stage::Idle;
  }

  // The device with this address among this one and those behind it
  virtual Device* find(int wanted) { return wanted == address ? this : nullptr; }
  virtual void step(uint64_t /*clock*/) {}

  Answer setup(const Bytes& data) {
    if (data.size() != 8) {
      error("a setup packet of %zu bytes", data.size());
      return Answer::None;
    }
    std::copy(data.begin(), data.end(), request_);
    length_ = le16(request_ + 6);
    reply_.clear();
    sent_ = 0;
    toggle0_ = 1;
    const bool to_host = request_[0] & 0x80;
    bool good = true;
    if (to_host || length_ == 0) good = standard(request_, reply_) || device_request(request_, reply_);
    if (reply_.size() > length_) reply_.resize(length_);
    stage_ = !good ? Stage::Stalled : length_ == 0 ? Stage::Status : Stage::Data;
    return Answer::Ack;
  }

  Answer in(int ep, size_t packet, int toggle, Bytes& data) {
    data.clear();
    if (ep != 0) {
      if (!configured_) return Answer::None;
      if (halts_[1] >> ep & 1) return Answer::Stall;
      const Answer answer = endpoint_in(ep, packet, data);
      if (answer == Answer::Stall) halts_[1] |= 1u << ep;
      if (answer == Answer::Ack) check_toggle(1, ep, toggle);
      return answer;
    }
    // The host asks for 8 bytes first, because it does not know the size of the packets.
    if (packet != max_packet0() && (packet != 8 || reply_.size() > 8)) error("control packets of %zu bytes", packet);
    const bool to_host = request_[0] & 0x80;
    if (stage_ == Stage::Stalled) return Answer::Stall;
    if (stage_ == Stage::Data && to_host) {
      if (toggle != toggle0_) error("wrong toggle in the data of a control transfer");
      toggle0_ ^= 1;
      const size_t count = std::min(packet, reply_.size() - sent_);
      data.assign(reply_.begin() + static_cast<long>(sent_), reply_.begin() + static_cast<long>(sent_ + count));
      sent_ += count;
      return Answer::Ack;
    }
    if (to_host || (stage_ != Stage::Status)) {
      error("an unexpected IN for a control endpoint");
      return Answer::Stall;
    }
    if (toggle != 1) error("wrong toggle in the status of a control transfer");
    finish_request();
    return Answer::Ack;
  }

  Answer out(int ep, int toggle, const Bytes& data) {
    if (ep != 0) {
      if (!configured_) return Answer::None;
      if (halts_[0] >> ep & 1) return Answer::Stall;
      const Answer answer = endpoint_out(ep, data);
      if (answer == Answer::Stall) halts_[0] |= 1u << ep;
      if (answer == Answer::Ack) check_toggle(0, ep, toggle);
      return answer;
    }
    if (stage_ == Stage::Stalled) return Answer::Stall;
    if (!(request_[0] & 0x80) || !data.empty()) {
      error("data to a control endpoint, which no request here has");
      return Answer::Stall;
    }
    if (toggle != 1) error("wrong toggle in the status of a control transfer");
    stage_ = Stage::Idle;
    return Answer::Ack;
  }

 protected:
  virtual size_t max_packet0() const { return speed == Speed::Low ? 8 : 64; }
  virtual Bytes device_descriptor() const = 0;
  virtual Bytes configuration() const = 0;
  virtual bool device_request(const uint8_t* request, Bytes& reply) = 0;
  virtual Answer endpoint_in(int ep, size_t packet, Bytes& data) = 0;
  virtual Answer endpoint_out(int ep, const Bytes& data) = 0;
  virtual void unhalted() {}

  bool configured_ = false;

 private:
  enum class Stage { Idle, Data, Status, Stalled };

  void check_toggle(int in, int ep, int toggle) {
    if ((toggles_[in] >> ep & 1) != static_cast<unsigned>(toggle)) {
      error("wrong toggle at device %d endpoint %d %s", address, ep, in ? "in" : "out");
    }
    toggles_[in] ^= 1u << ep;
  }

  bool standard(const uint8_t* r, Bytes& reply) {
    if (r[0] == 0x80 && r[1] == 6) {
      if (r[3] == 1) reply = device_descriptor();
      else if (r[3] == 2) reply = configuration();
      else return false;
      return true;
    }
    if (r[0] == 0x80 && r[1] == 0) {
      reply = {0, 0};
      return true;
    }
    if (r[0] == 0 && r[1] == 5) {
      new_address_ = r[2];
      return true;
    }
    if (r[0] == 0 && r[1] == 9) return r[2] <= 1;
    if (r[0] == 2 && r[1] == 1 && le16(r + 2) == 0) return true;
    return false;
  }

  // Changes happen when the status has been sent.
  void finish_request() {
    stage_ = Stage::Idle;
    if (request_[0] == 0 && request_[1] == 5) address = new_address_;
    if (request_[0] == 0 && request_[1] == 9) {
      configured_ = request_[2] != 0;
      toggles_[0] = toggles_[1] = halts_[0] = halts_[1] = 0;
    }
    if (request_[0] == 2 && request_[1] == 1) {
      const int in = request_[4] >> 7, ep = request_[4] & 15;
      halts_[in] &= ~(1u << ep);
      toggles_[in] &= ~(1u << ep);
      unhalted();
    }
  }

  uint8_t request_[8] = {};
  size_t length_ = 0, sent_ = 0;
  Bytes reply_;
  Stage stage_ = Stage::Idle;
  int toggle0_ = 1, new_address_ = 0;
  unsigned toggles_[2] = {}, halts_[2] = {};
};

// A hub with a single transaction translator
class Hub : public Device {
 public:
  Hub(int ports, uint16_t vendor, uint16_t product)
      : Device(Speed::High), ports_(static_cast<size_t>(ports)), vendor_(vendor), product_(product) {}

  void plug(int port, Device* device) {
    Port& p = ports_[static_cast<size_t>(port - 1)];
    p.device = device;
    if (p.powered) connect(p);
  }
  void unplug(int port) {
    Port& p = ports_[static_cast<size_t>(port - 1)];
    p.device = nullptr;
    if (p.status & Connected) p.change |= 1;
    if (p.status & Enabled) p.change |= 2;
    p.status &= Powered;
  }

  void reset() override {
    Device::reset();
    for (Port& p : ports_) {
      p.status = p.change = 0;
      p.powered = false;
      p.reset_until = 0;
    }
  }

  Device* find(int wanted) override {
    if (wanted == address) return this;
    for (Port& p : ports_) {
      if (p.device && (p.status & Enabled)) {
        if (Device* found = p.device->find(wanted)) return found;
      }
    }
    return nullptr;
  }

  // The device at a port, for split transactions
  Device* at(int port) {
    if (port < 1 || port > static_cast<int>(ports_.size())) return nullptr;
    Port& p = ports_[static_cast<size_t>(port - 1)];
    return (p.status & Enabled) ? p.device : nullptr;
  }

  void step(uint64_t clock) override {
    now_ = clock;
    for (Port& p : ports_) {
      if (p.reset_until != 0 && clock >= p.reset_until) {
        p.reset_until = 0;
        p.status &= ~Resetting;
        p.change |= 16;
        if (p.device) {
          p.status |= Enabled | (p.device->speed == Speed::High ? 1u << 10 : p.device->speed == Speed::Low ? 1u << 9 : 0);
        }
      }
      if (p.device) p.device->step(clock);
    }
  }

 protected:
  Bytes device_descriptor() const override {
    return {18, 1, 0, 2, 9, 0, 1, 64, static_cast<uint8_t>(vendor_), static_cast<uint8_t>(vendor_ >> 8),
            static_cast<uint8_t>(product_), static_cast<uint8_t>(product_ >> 8), 0, 1, 0, 0, 0, 1};
  }
  Bytes configuration() const override {
    return {9, 2, 25, 0, 1, 1, 0, 0xE0, 1, 9, 4, 0, 0, 1, 9, 0, 0, 0, 7, 5, 0x81, 3, 1, 0, 12};
  }

  bool device_request(const uint8_t* r, Bytes& reply) override {
    const size_t port = r[4];
    if (r[0] == 0xA0 && r[1] == 6 && r[3] == 0x29) {
      reply = {9, 0x29, static_cast<uint8_t>(ports_.size()), 0xE9, 0, 5, 50, 0, 0xFF};
      return true;
    }
    if (r[0] == 0xA0 && r[1] == 0) {
      reply = {0, 0, 0, 0};
      return true;
    }
    if (r[0] == 0x20) return true;
    if (port < 1 || port > ports_.size()) return false;
    Port& p = ports_[port - 1];
    if (r[0] == 0xA3 && r[1] == 0) {
      reply = {static_cast<uint8_t>(p.status), static_cast<uint8_t>(p.status >> 8), static_cast<uint8_t>(p.change),
               static_cast<uint8_t>(p.change >> 8)};
      return true;
    }
    if (r[0] == 0x23 && r[1] == 3) {
      if (r[2] == 8) {
        p.powered = true;
        p.status |= Powered;
        if (p.device) connect(p);
        return true;
      }
      if (r[2] == 4) {
        if (!(p.status & Connected)) return true;
        p.status = (p.status & ~Enabled) | Resetting;
        p.reset_until = now_ + 250'000;  // 10 ms
        p.device->reset();
        return true;
      }
      return false;
    }
    if (r[0] == 0x23 && r[1] == 1) {
      if (r[2] >= 16 && r[2] <= 20) {
        p.change &= ~(1u << (r[2] - 16));
        return true;
      }
      if (r[2] == 1) {
        p.status &= ~Enabled;
        return true;
      }
    }
    return false;
  }

  Answer endpoint_in(int ep, size_t /*packet*/, Bytes& data) override {
    if (ep != 1) return Answer::None;
    uint8_t map = 0;
    for (size_t i = 0; i < ports_.size(); ++i) map |= ports_[i].change ? 2u << i : 0;
    if (map == 0) return Answer::Nak;
    data = {map};
    return Answer::Ack;
  }
  Answer endpoint_out(int, const Bytes&) override { return Answer::None; }

 private:
  static constexpr unsigned Connected = 1, Enabled = 2, Resetting = 16, Powered = 256;

  struct Port {
    Device* device = nullptr;
    unsigned status = 0, change = 0;
    bool powered = false;
    uint64_t reset_until = 0;
  };

  void connect(Port& p) {
    p.status |= Connected | Powered;
    p.change |= 1;
  }

  std::vector<Port> ports_;
  uint16_t vendor_, product_;
  uint64_t now_ = 0;
};

// Bulk-only mass storage with an image file as its contents. Like many sticks it refuses the first command after a reset, and
// it stalls when it has no data for a command.
class MemoryStick : public Device {
 public:
  MemoryStick(const std::string& file, Speed speed) : Device(speed), file_(file) {
    std::ifstream in(file, std::ios::binary);
    disk_.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    if (disk_.empty() || disk_.size() % 512) error("%s is not an image of sectors", file.c_str());
  }

  void reset() override {
    Device::reset();
    phase_ = Phase::Command;
    attention_ = true;
    broken_ = false;
  }

  // Writes the contents back
  bool save() const {
    std::ofstream out(file_, std::ios::binary);
    out.write(reinterpret_cast<const char*>(disk_.data()), static_cast<std::streamsize>(disk_.size()));
    return static_cast<bool>(out);
  }

 protected:
  Bytes device_descriptor() const override {
    return {18, 1, 0, 2, 0, 0, 0, 64, 0x09, 0x12, 1, 0, 0, 1, 0, 0, 0, 1};
  }
  Bytes configuration() const override {
    const uint8_t low = packet() & 0xFF, high = packet() >> 8;
    return {9, 2, 32, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 2, 8, 6, 0x50, 0,
            7, 5, 0x82, 2, low, high, 0, 7, 5, 0x03, 2, low, high, 0};
  }
  bool device_request(const uint8_t* r, Bytes& reply) override {
    if (r[0] == 0xA1 && r[1] == 0xFE) {
      reply = {0};
      return true;
    }
    if (r[0] == 0x21 && r[1] == 0xFF) {
      phase_ = Phase::Command;
      broken_ = false;
      return true;
    }
    return false;
  }

  Answer endpoint_out(int ep, const Bytes& data) override {
    if (ep != 3 || broken_) return Answer::Stall;
    if (data.size() > packet()) error("a packet of %zu bytes for the memory stick", data.size());
    if (phase_ == Phase::Command) return command(data);
    if (phase_ != Phase::DataOut) {
      error("the memory stick did not expect data");
      return Answer::Stall;
    }
    if (busy()) return Answer::Nak;
    for (uint8_t byte : data) {
      if (left_ == 0) {
        error("too much data for the memory stick");
        break;
      }
      disk_[position_++] = byte;
      --left_;
    }
    if (left_ == 0) phase_ = Phase::Status;
    return Answer::Ack;
  }

  Answer endpoint_in(int ep, size_t size, Bytes& data) override {
    if (ep != 2 || broken_) return Answer::Stall;
    if (size != packet()) error("packets of %zu bytes at the memory stick", size);
    if (phase_ == Phase::StallIn) {
      phase_ = Phase::Status;
      return Answer::Stall;
    }
    if (busy()) return Answer::Nak;
    if (phase_ == Phase::DataIn) {
      const size_t count = std::min(size, reply_.size() - sent_);
      data.assign(reply_.begin() + static_cast<long>(sent_), reply_.begin() + static_cast<long>(sent_ + count));
      sent_ += count;
      if (sent_ == reply_.size()) phase_ = Phase::Status;
      return Answer::Ack;
    }
    if (phase_ != Phase::Status) return Answer::Nak;
    data.resize(13);
    std::memcpy(data.data(), "USBS", 4);
    std::memcpy(&data[4], &tag_, 4);
    std::memcpy(&data[8], &residue_, 4);
    data[12] = failed_;
    phase_ = Phase::Command;
    return Answer::Ack;
  }

 private:
  enum class Phase { Command, DataIn, DataOut, StallIn, Status };

  size_t packet() const { return speed == Speed::High ? 512 : 64; }
  bool busy() { return random_() % 4 == 0; }

  Answer command(const Bytes& data) {
    if (data.size() != 31 || std::memcmp(data.data(), "USBC", 4) != 0) {
      error("a command block of %zu bytes", data.size());
      broken_ = true;
      return Answer::Stall;
    }
    std::memcpy(&tag_, &data[4], 4);
    const uint32_t length = le32(&data[8]);
    const bool in = data[12] & 0x80;
    const uint8_t* c = &data[15];
    reply_.clear();
    sent_ = left_ = 0;
    failed_ = 0;
    if (c[0] == 0x03) {
      reply_.assign(18, 0);
      reply_[0] = 0x70;
      reply_[2] = static_cast<uint8_t>(key_);
      reply_[7] = 10;
      reply_[12] = static_cast<uint8_t>(code_);
      key_ = code_ = 0;
    } else if (c[0] == 0x12) {
      reply_.assign(36, ' ');
      const uint8_t head[8] = {0, 0x80, 4, 2, 31, 0, 0, 0};
      std::copy(head, head + 8, reply_.begin());
      std::memcpy(&reply_[8], "TEST", 4);
      std::memcpy(&reply_[16], "MEMORY STICK", 12);
    } else if (attention_) {
      attention_ = false;
      refuse(6, 0x28);
    } else if (c[0] == 0x00) {
    } else if (c[0] == 0x25) {
      const uint32_t last = static_cast<uint32_t>(disk_.size() / 512 - 1);
      reply_ = {static_cast<uint8_t>(last >> 24), static_cast<uint8_t>(last >> 16), static_cast<uint8_t>(last >> 8),
                static_cast<uint8_t>(last), 0, 0, 2, 0};
    } else if (c[0] == 0x28 || c[0] == 0x2A) {
      const size_t start = static_cast<size_t>(be32(c + 2)) * 512, size = static_cast<size_t>(c[7] << 8 | c[8]) * 512;
      if (size != length || start + size > disk_.size() || in != (c[0] == 0x28)) {
        error("a wrong command to read or write");
        refuse(5, 0x21);
      } else if (in) {
        reply_.assign(disk_.begin() + static_cast<long>(start), disk_.begin() + static_cast<long>(start + size));
      } else {
        position_ = start;
        left_ = size;
      }
    } else {
      refuse(5, 0x20);  // a command it does not know, such as the one that empties caches
    }
    if (reply_.size() > length) reply_.resize(length);
    residue_ = length - static_cast<uint32_t>(reply_.size() + left_);
    phase_ = left_ ? Phase::DataOut : !reply_.empty() ? Phase::DataIn : length && in ? Phase::StallIn : Phase::Status;
    return Answer::Ack;
  }

  void refuse(int key, int code) {
    failed_ = 1;
    key_ = key;
    code_ = code;
  }

  std::string file_;
  Bytes disk_, reply_;
  Phase phase_ = Phase::Command;
  bool attention_ = true, broken_ = false;
  uint32_t tag_ = 0, residue_ = 0;
  uint8_t failed_ = 0;
  int key_ = 0, code_ = 0;
  size_t sent_ = 0, position_ = 0, left_ = 0;
  std::minstd_rand random_;
};

// A device that sends its reports by itself, one every 20 ms, after it has been told to start
class Reporter : public Device {
 public:
  Reporter(Speed speed, std::vector<Bytes> reports) : Device(speed), reports_(std::move(reports)) {}

  void step(uint64_t clock) override {
    if (clock - last_ >= 500'000) ready_ = true;
    now_ = clock;
  }
  void start() { started_ = true; }
  void add(Bytes report) { reports_.push_back(std::move(report)); }
  bool finished() const { return next_ == reports_.size() && ready_; }

 protected:
  Answer endpoint_in(int ep, size_t size, Bytes& data) override {
    if (ep != 1) return ep == 2 ? Answer::Nak : Answer::Stall;
    if (!started_ || !ready_ || next_ == reports_.size()) return Answer::Nak;
    if (size < reports_[next_].size()) error("reports of %zu bytes at device %d", size, address);
    data = reports_[next_++];
    ready_ = false;
    last_ = now_;
    return Answer::Ack;
  }
  Answer endpoint_out(int, const Bytes&) override { return Answer::Stall; }

 private:
  std::vector<Bytes> reports_;
  size_t next_ = 0;
  bool ready_ = false, started_ = false;
  uint64_t last_ = 0, now_ = 0;
};

// A low-speed keyboard, with a second interface for its volume keys. Its last report holds a key down.
class Keyboard : public Reporter {
 public:
  Keyboard()
      : Reporter(Speed::Low, {{0, 0, 0x04, 0, 0, 0, 0, 0},
                              {0x02, 0, 0x04, 0x2C, 0, 0, 0, 0},
                              {0x02, 0, 1, 1, 1, 1, 1, 1},  // too many keys
                              {0xF0, 0, 0x1D, 0x1E, 0x27, 0x52, 0x4F, 0x65},
                              {0, 0, 0, 0, 0, 0, 0, 0},
                              {0, 0, 0x1A, 0, 0, 0, 0, 0}}) {}
  explicit Keyboard(std::vector<Bytes> reports) : Reporter(Speed::Low, std::move(reports)) {}

 protected:
  Bytes device_descriptor() const override { return {18, 1, 0x10, 1, 0, 0, 0, 8, 0x5E, 4, 2, 0, 0, 1, 0, 0, 0, 1}; }
  Bytes configuration() const override {
    return {9, 2, 59, 0, 2, 1, 0, 0xA0, 50, 9, 4, 0, 0, 1, 3, 1, 1, 0, 9, 0x21, 0x10, 1, 0, 1, 0x22, 63, 0, 7, 5, 0x81, 3, 8, 0, 10,
            9, 4, 1, 0, 1, 3, 0, 0, 0, 9, 0x21, 0x10, 1, 0, 1, 0x22, 25, 0, 7, 5, 0x82, 3, 4, 0, 10};
  }
  bool device_request(const uint8_t* r, Bytes& reply) override {
    if (r[0] == 0x81 && r[1] == 6 && r[3] == 0x22 && r[4] == 1) {
      reply = {0x05, 0x0C, 0x09, 1, 0xA1, 1, 0x85, 1, 0x19, 0, 0x2A, 0x3C, 2, 0x15, 0, 0x26, 0x3C, 2, 0x95, 1, 0x75, 16, 0x81, 0, 0xC0};
      return true;
    }
    if (r[0] == 0x21 && r[1] == 0x0B && r[4] == 0) {
      boot_ = r[2] == 0;
      return true;
    }
    return false;  // also the one for the time between reports, as some keyboards do
  }
  Answer endpoint_in(int ep, size_t size, Bytes& data) override {
    if (!boot_) error("a keyboard is asked for reports that the driver does not know");
    return Reporter::endpoint_in(ep, size, data);
  }

 private:
  bool boot_ = false;
};

// A pad as an Xbox 360 has it
class XboxPad : public Reporter {
 public:
  XboxPad() : Reporter(Speed::Full, {report(0x01, 0x10, 0, 0), report(0x18, 0x80, 0, 0), report(0, 0x03, -30000, 30000), report(0, 0, 0, 0)}) {}

 protected:
  Bytes device_descriptor() const override { return {18, 1, 0, 2, 0xFF, 0xFF, 0xFF, 64, 0x5E, 4, 0x8E, 2, 0, 1, 0, 0, 0, 1}; }
  Bytes configuration() const override {
    return {9, 2, 49, 0, 1, 1, 0, 0xA0, 250, 9, 4, 0, 0, 2, 0xFF, 0x5D, 1, 0,
            17, 0x21, 0, 1, 1, 0x25, 0x81, 0x14, 0, 0, 0, 0, 0x13, 1, 8, 0, 0,
            7, 5, 0x81, 3, 32, 0, 4, 7, 5, 1, 3, 32, 0, 8};
  }
  bool device_request(const uint8_t*, Bytes&) override { return false; }

 private:
  static Bytes report(int first, int second, int x, int y) {
    Bytes data(20);
    data[1] = 20;
    data[2] = static_cast<uint8_t>(first);
    data[3] = static_cast<uint8_t>(second);
    data[6] = static_cast<uint8_t>(x);
    data[7] = static_cast<uint8_t>(x >> 8);
    data[8] = static_cast<uint8_t>(y);
    data[9] = static_cast<uint8_t>(y >> 8);
    return data;
  }
};

// A full-speed pad that describes its reports: number 3, two axes, a hat, and 12 buttons
class HidPad : public Reporter {
 public:
  HidPad() : Reporter(Speed::Full, {{3, 128, 128, 0x2F, 0}, {3, 0, 255, 0x0F, 0}, {3, 128, 128, 3, 0}, {3, 128, 128, 0x0F, 0x20}}) {}

 protected:
  Bytes device_descriptor() const override { return {18, 1, 0x10, 1, 0, 0, 0, 64, 0x79, 0, 0x11, 0, 0, 1, 0, 0, 0, 1}; }
  Bytes configuration() const override {
    const uint8_t size = static_cast<uint8_t>(description().size());
    return {9, 2, 34, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 1, 3, 0, 0, 0, 9, 0x21, 0x10, 1, 0, 1, 0x22, size, 0, 7, 5, 0x81, 3, 8, 0, 10};
  }
  bool device_request(const uint8_t* r, Bytes& reply) override {
    if (r[0] == 0x81 && r[1] == 6 && r[3] == 0x22) {
      reply = description();
      return true;
    }
    return r[0] == 0x21 && r[1] == 0x0A;
  }

 private:
  static Bytes description() {
    return {0x05, 1, 0x09, 4, 0xA1, 1, 0x85, 3, 0x09, 0x30, 0x09, 0x31, 0x15, 0, 0x26, 0xFF, 0, 0x75, 8, 0x95, 2, 0x81, 2,
            0x09, 0x39, 0x15, 0, 0x25, 7, 0x75, 4, 0x95, 1, 0x81, 0x42, 0x05, 9, 0x19, 1, 0x29, 12, 0x25, 1, 0x75, 1, 0x95, 12,
            0x81, 2, 0xC0};
  }
};

}  // namespace usb
