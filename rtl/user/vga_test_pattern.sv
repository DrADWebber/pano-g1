// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// VGA test picture: red, green, blue and grey ramps from top to bottom.
//
// Each ramp has 256 steps of two pixels. An uneven blue ramp means that blue bits 1 and 2 are
// swapped (see docs/spec/hardware.md).

module vga_test_pattern (
  input  logic                  clk_i,
  input  logic                  rst_ni,
  input  pano_g1_pkg::vga_req_t vga_req_i,
  output pano_g1_pkg::rgb_t     vga_rgb_o
);

  pano_g1_pkg::rgb_t rgb_q, rgb_d;
  logic [7:0]        level;

  assign level = vga_req_i.x[8:1];

  always_comb begin
    rgb_d = '0;
    if (vga_req_i.valid && !vga_req_i.x[9]) begin
      unique case (vga_req_i.y[8:7])
        2'd0:    rgb_d.r = level;
        2'd1:    rgb_d.g = level;
        2'd2:    rgb_d.b = level;
        default: rgb_d   = {3{level}};
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rgb_q <= '0;
    end else begin
      rgb_q <= rgb_d;
    end
  end

  assign vga_rgb_o = rgb_q;

  logic unused_req;
  assign unused_req = ^{vga_req_i.frame_start, vga_req_i.x[0], vga_req_i.y[9], vga_req_i.y[6:0]};

endmodule
