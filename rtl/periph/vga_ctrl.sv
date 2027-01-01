// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// 640x480 VGA timing generator for the THS8135 video DAC.
//
// The pixel clock is clk_i at 25 MHz, which gives about 59.5 Hz. The user IP receives a pixel
// position and must return its colour exactly one clock later, which suits a block RAM read.

module vga_ctrl (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // User side
  output pano_g1_pkg::vga_req_t req_o,
  input  pano_g1_pkg::rgb_t     rgb_i,

  // DAC and connector pins
  output pano_g1_pkg::rgb_t     vga_rgb_o,
  output logic                  vga_blank_no,
  output logic                  vga_hsync_no,
  output logic                  vga_vsync_no
);

  localparam logic [9:0] HActive    = 10'd640;
  localparam logic [9:0] HSyncStart = 10'd656;
  localparam logic [9:0] HSyncEnd   = 10'd752;
  localparam logic [9:0] HTotal     = 10'd800;
  localparam logic [9:0] VActive    = 10'd480;
  localparam logic [9:0] VSyncStart = 10'd490;
  localparam logic [9:0] VSyncEnd   = 10'd492;
  localparam logic [9:0] VTotal     = 10'd525;

  logic [9:0] h_cnt_q, h_cnt_d, v_cnt_q, v_cnt_d;
  logic       h_last, v_last;

  assign h_last = (h_cnt_q == HTotal - 10'd1);
  assign v_last = (v_cnt_q == VTotal - 10'd1);

  always_comb begin
    h_cnt_d = h_cnt_q + 10'd1;
    v_cnt_d = v_cnt_q;
    if (h_last) begin
      h_cnt_d = '0;
      v_cnt_d = v_last ? '0 : v_cnt_q + 10'd1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      h_cnt_q <= '0;
      v_cnt_q <= '0;
    end else begin
      h_cnt_q <= h_cnt_d;
      v_cnt_q <= v_cnt_d;
    end
  end

  assign req_o.valid       = (h_cnt_q < HActive) && (v_cnt_q < VActive);
  assign req_o.frame_start = (h_cnt_q == '0) && (v_cnt_q == '0);
  assign req_o.x           = h_cnt_q;
  assign req_o.y           = v_cnt_q;

  // Stage 1 lines the timing up with the returned colour. Stage 2 is the output flops.
  logic              valid_q, hsync_q, vsync_q;
  logic              blank_nq, hsync_nq, vsync_nq;
  pano_g1_pkg::rgb_t rgb_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      valid_q  <= 1'b0;
      hsync_q  <= 1'b0;
      vsync_q  <= 1'b0;
      rgb_q    <= '0;
      blank_nq <= 1'b0;
      hsync_nq <= 1'b1;
      vsync_nq <= 1'b1;
    end else begin
      valid_q  <= req_o.valid;
      hsync_q  <= (h_cnt_q >= HSyncStart) && (h_cnt_q < HSyncEnd);
      vsync_q  <= (v_cnt_q >= VSyncStart) && (v_cnt_q < VSyncEnd);
      rgb_q    <= valid_q ? rgb_i : '0;
      blank_nq <= valid_q;
      hsync_nq <= ~hsync_q;
      vsync_nq <= ~vsync_q;
    end
  end

  assign vga_rgb_o    = rgb_q;
  assign vga_blank_no = blank_nq;
  assign vga_hsync_no = hsync_nq;
  assign vga_vsync_no = vsync_nq;

endmodule
