// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Carries a one-clock pulse from one clock domain to another. Pulses must be at least three
// destination clocks apart. Both resets must be asserted together.

module prim_pulse_sync (
  input  logic clk_src_i,
  input  logic rst_src_ni,
  input  logic pulse_i,

  input  logic clk_dst_i,
  input  logic rst_dst_ni,
  output logic pulse_o
);

  logic toggle_q, toggle_dst, toggle_dst_q;

  always_ff @(posedge clk_src_i or negedge rst_src_ni) begin
    if (!rst_src_ni) begin
      toggle_q <= 1'b0;
    end else begin
      toggle_q <= toggle_q ^ pulse_i;
    end
  end

  prim_flop_2sync #(
    .Width(1)
  ) u_sync (
    .clk_i (clk_dst_i),
    .rst_ni(rst_dst_ni),
    .d_i   (toggle_q),
    .q_o   (toggle_dst)
  );

  always_ff @(posedge clk_dst_i or negedge rst_dst_ni) begin
    if (!rst_dst_ni) begin
      toggle_dst_q <= 1'b0;
    end else begin
      toggle_dst_q <= toggle_dst;
    end
  end

  assign pulse_o = toggle_dst ^ toggle_dst_q;

endmodule
