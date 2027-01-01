// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The ZX Spectrum with its cache and picture on the real SDRAM controller, next to a port that reads as much as
// the display and the host's CPU together.

module zx_tb #(
  parameter int unsigned CacheBytes = 4096
) (
  input  logic               clk_i,
  input  logic               rst_ni,
  input  logic               unlimited_i,
  input  logic               hold_i,
  output logic               idle_o,
  input  logic [15:0]        cart_i,
  input  logic [63:0]        keys_i,
  input  logic [4:0]         joystick_i,
  input  logic               play_i,
  input  logic               rewind_i,
  input  logic               flush_i,
  output logic               flushed_o,
  input  logic               other_i,        // another port wants 64 bytes
  input  logic [15:0]        other_addr_i,
  output logic               other_ready_o,
  input  logic               shown_i,
  output logic [24:18]       show_o,
  output logic [24:18]       drawn_o,        // the last complete picture
  output logic               written_o,      // nothing of the picture is left to write
  output logic               frame_o,
  output logic [14:0]        audio_o,
  output logic [31:0]        time_o,
  output logic               late_o
);

  pano_soc_pkg::mem_req_t [2:0] mem_req;
  pano_soc_pkg::mem_rsp_t [2:0] mem_rsp;
  pano_g1_pkg::sdram_req_t      sdram;
  logic [63:0]                  sdram_rdata;

  logic        valid, we, ready, pix_valid, pix_ready;
  logic [20:0] addr;
  logic [7:0]  wdata, rdata, pix_y;
  logic [8:0]  pix_x;
  logic [11:0] pix_rgb;

  zx_core u_core (
    .clk_i,
    .rst_ni,
    .unlimited_i,
    .hold_i,
    .idle_o,
    .cart_i,
    .keys_i,
    .joystick_i,
    .play_i,
    .rewind_i,
    .host_valid_i(1'b0),
    .host_we_i   (1'b0),
    .host_addr_i ('0),
    .host_wdata_i('0),
    .host_ready_o(),
    .host_rdata_o(),
    .mem_valid_o (valid),
    .mem_we_o    (we),
    .mem_addr_o  (addr),
    .mem_wdata_o (wdata),
    .mem_ready_i (ready),
    .mem_rdata_i (rdata),
    .pix_valid_o (pix_valid),
    .pix_y_o     (pix_y),
    .pix_x_o     (pix_x),
    .pix_rgb_o   (pix_rgb),
    .pix_ready_i (pix_ready),
    .frame_o,
    .audio_o,
    .time_o,
    .late_o
  );

  machine_cache #(
    .AddrWidth(21),
    .SizeBytes(CacheBytes)
  ) u_cache (
    .clk_i,
    .rst_ni,
    .base_i   (4'd0),
    .valid_i  (valid),
    .we_i     (we),
    .addr_i   (addr),
    .wdata_i  (wdata),
    .ready_o  (ready),
    .rdata_o  (rdata),
    .flush_i,
    .flushed_o,
    .mem_req_o(mem_req[0]),
    .mem_rsp_i(mem_rsp[0])
  );

  machine_picture u_picture (
    .clk_i,
    .rst_ni,
    .base_i     (5'd2),
    .pix_valid_i(pix_valid),
    .pix_y_i    (pix_y),
    .pix_x_i    (pix_x),
    .pix_rgb_i  (pix_rgb),
    .pix_ready_o(pix_ready),
    .frame_i    (frame_o),
    .shown_i,
    .show_o,
    .mem_req_o  (mem_req[1]),
    .mem_rsp_i  (mem_rsp[1])
  );
  assign drawn_o   = {5'd2, u_picture.latest_q};
  assign written_o = ~u_picture.full_q;

  assign mem_req[2] = '{valid: other_i, addr: {3'd3, other_addr_i, 3'd0}, len: 3'd3, default: '0};

  assign other_ready_o = mem_rsp[2].ready;

  sdram_ctrl #(
    .NumPorts  (3),
    .InitCycles(40)
  ) u_ctrl (
    .clk_i,
    .rst_ni,
    .req_i        (mem_req),
    .rsp_o        (mem_rsp),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model #(
    .Words(2 * 1024 * 1024)
  ) u_model (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

endmodule
