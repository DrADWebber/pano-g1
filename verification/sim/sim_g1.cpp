// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Runs the simulated G1 with its network connected to a UDP socket, as fast as possible until it is
// told to stop.
//
//   sim_g1 +rom=<loader.hex> +net=<port> +peer=<port> [+flash=<file>] [+flash_save=<file>]
//          [+sector=<bytes>] [+button] [+no_link] [+picture=<file.ppm>]
//
// Each UDP datagram on 127.0.0.1:<net port> is one Ethernet frame without its check sequence. The
// G1's frames go to the peer port. A datagram that is too short to be a frame is a command:
//
//   cut            end the simulation like a power cut
//   reset          reset the G1 without clearing its RAM
//   bad            damage the next frame
//   link0, link1   change the link
//   time           answer with the number of clocks so far, as 8 bytes
//
// The UART output goes to stdout. With +picture, the last frame on the monitor is saved at the end.

#include <arpa/inet.h>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <string>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

#include "Vg1_sim.h"
#include "frame_file.h"
#include "uart_receiver.h"
#include "verilated.h"

namespace {

volatile std::sig_atomic_t stop = 0;

uint32_t crc32(const std::vector<uint8_t>& data) {
  uint32_t crc = ~0u;
  for (const uint8_t byte : data) {
    crc ^= byte;
    for (int i = 0; i < 8; ++i) crc = crc >> 1 ^ (crc & 1 ? 0xEDB88320u : 0);
  }
  return ~crc;
}

class Network {
 public:
  Network(int port, int peer) : socket_(socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0)) {
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<uint16_t>(port));
    if (bind(socket_, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
      std::perror("sim_g1: bind");
      std::exit(EXIT_FAILURE);
    }
    peer_ = address;
    peer_.sin_port = htons(static_cast<uint16_t>(peer));
  }
  ~Network() { close(socket_); }

  // Moves waiting datagrams into the queue.
  void poll() {
    uint8_t data[2048];
    ssize_t size;
    while ((size = recv(socket_, data, sizeof(data), 0)) >= 0) {
      if (size >= 14) {
        std::vector<uint8_t> frame(data, data + size);
        if (frame.size() < 60) frame.resize(60);
        uint32_t crc = crc32(frame);
        if (damage_next_) crc ^= 1;
        damage_next_ = false;
        for (int i = 0; i < 4; ++i) frame.push_back(static_cast<uint8_t>(crc >> 8 * i));
        frame.insert(frame.begin(), {0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0xD5});
        queue_.push_back(std::move(frame));
      } else {
        const std::string command(data, data + size);
        if (command == "cut") stop = 1;
        if (command == "reset") reset_clocks = 10;
        if (command == "bad") damage_next_ = true;
        if (command == "time") {
          sendto(socket_, &cycle, sizeof(cycle), 0, reinterpret_cast<sockaddr*>(&peer_),
                 sizeof(peer_));
        }
        if (command == "link0") link = false;
        if (command == "link1") link = true;
      }
    }
  }

  void drive(Vg1_sim& top) {
    top.rx_dv_i = 0;
    top.rx_d_i = 0;
    if (gap_ > 0) {
      --gap_;
    } else if (!queue_.empty()) {
      const auto& frame = queue_.front();
      top.rx_dv_i = 1;
      top.rx_d_i = frame[nibble_ / 2] >> (nibble_ % 2 * 4) & 0xF;
      if (++nibble_ == 2 * frame.size()) {
        queue_.pop_front();
        nibble_ = 0;
        gap_ = 24;
      }
    }
  }

  void sample(const Vg1_sim& top) {
    if (top.tx_en_o) {
      sent_.push_back(top.tx_d_o);
    } else if (!sent_.empty()) {
      std::vector<uint8_t> frame;
      for (size_t i = 16; i + 1 < sent_.size(); i += 2) {
        frame.push_back(static_cast<uint8_t>(sent_[i] | sent_[i + 1] << 4));
      }
      sent_.clear();
      if (!top.link_o) return;  // lost
      uint32_t crc = 0;
      for (size_t i = 0; i < 4 && frame.size() >= 64; ++i) {
        crc |= static_cast<uint32_t>(frame[frame.size() - 4 + i]) << 8 * i;
      }
      if (frame.size() < 64) {
        std::fprintf(stderr, "[sim] the G1 sent a short frame\n");
        ++errors;
        return;
      }
      frame.resize(frame.size() - 4);
      if (crc32(frame) != crc) {
        std::fprintf(stderr, "[sim] the G1 sent a frame with a wrong check sequence\n");
        ++errors;
      }
      sendto(socket_, frame.data(), frame.size(), 0, reinterpret_cast<sockaddr*>(&peer_),
             sizeof(peer_));
    }
  }

  bool link = true;
  int reset_clocks = 0;
  uint64_t cycle = 0;
  int errors = 0;

 private:
  int socket_;
  sockaddr_in peer_{};
  std::deque<std::vector<uint8_t>> queue_;
  size_t nibble_ = 0;
  int gap_ = 0;
  bool damage_next_ = false;
  std::vector<uint8_t> sent_;
};

}  // namespace

int main(int argc, char** argv) {
  prctl(PR_SET_PDEATHSIG, SIGTERM);  // do not outlive the test
  std::signal(SIGTERM, [](int) { stop = 1; });
  std::signal(SIGINT, [](int) { stop = 1; });
  auto ctx = std::make_unique<VerilatedContext>();
  ctx->commandArgs(argc, argv);
  const std::string port = ctx->commandArgsPlusMatch("net=");
  const std::string peer = ctx->commandArgsPlusMatch("peer=");
  if (port.empty() || peer.empty()) {
    std::fprintf(stderr, "usage: sim_g1 +rom=<loader.hex> +net=<port> +peer=<port> ...\n");
    return EXIT_FAILURE;
  }
  Network network(std::stoi(port.substr(5)), std::stoi(peer.substr(6)));
  network.link = std::string(ctx->commandArgsPlusMatch("no_link")).empty();

  auto top = std::make_unique<Vg1_sim>(ctx.get());
  UartReceiver receiver(25e6 / 115200);
  std::string picture = ctx->commandArgsPlusMatch("picture=");
  if (!picture.empty()) picture = picture.substr(9);
  FrameFile frame;
  top->uart_rx_i = 1;
  top->button_i = !std::string(ctx->commandArgsPlusMatch("button")).empty();

  // Low before the first clock edge, with a falling edge on the reset
  top->clk_i = 0;
  top->rst_ni = 1;
  top->eval();
  network.reset_clocks = 10;
  uint64_t& cycle = network.cycle;
  for (; !stop && !ctx->gotFinish(); ++cycle) {
    if (cycle % 512 == 0) network.poll();
    top->rst_ni = network.reset_clocks == 0;
    if (network.reset_clocks > 0) {
      --network.reset_clocks;
      receiver.restart();
    }
    top->cable_i = network.link;
    network.drive(*top);
    top->clk_i = 1;
    top->eval();
    top->clk_i = 0;
    top->eval();
    network.sample(*top);
    if (!picture.empty()) frame.step(top->vga_rgb_o, top->vga_visible_o, top->vga_vsync_no);
    ctx->timeInc(40);
    if (const int c = receiver.step(top->uart_tx_o); c >= 0) {
      std::putchar(c);
      std::fflush(stdout);
    }
  }
  top->final();
  if (!picture.empty() && !frame.write(picture)) ++network.errors;
  std::fprintf(stderr, "[sim] stopped after %llu cycles\n", static_cast<unsigned long long>(cycle));
  return network.errors == 0 && receiver.errors == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
