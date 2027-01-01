// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Every pulse arrives exactly once, whatever the two clocks do, if pulses are far enough apart.
// This does not model metastability, only every order of clock edges.

module fv_pulse_sync (
  input logic clk_src_i,
  input logic clk_dst_i,
  input logic pulse_i
);

  // Both domains leave reset at their first clock.
  logic rst_src_n = 1'b0;
  logic rst_dst_n = 1'b0;
  always @(posedge clk_src_i) rst_src_n <= 1'b1;
  always @(posedge clk_dst_i) rst_dst_n <= 1'b1;

  logic pulse, pulse_out;

  prim_pulse_sync dut (
    .clk_src_i,
    .rst_src_ni(rst_src_n),
    .pulse_i   (pulse),
    .clk_dst_i,
    .rst_dst_ni(rst_dst_n),
    .pulse_o   (pulse_out)
  );

  logic [3:0] sent     = 4'd0;
  logic [3:0] received = 4'd0;

  // Destination clocks since the last pulse, stopping at 3
  logic [3:0] noticed = 4'd0;
  logic [1:0] since_q = 2'd3;
  logic [1:0] since;
  assign since = (noticed != sent) ? 2'd0 : since_q;

  // Pulses are at least three destination clocks apart, and wait for both resets.
  assign pulse = pulse_i & rst_src_n & rst_dst_n & (since == 2'd3);

  always @(posedge clk_src_i) begin
    if (pulse) sent <= sent + 4'd1;
  end

  always @(posedge clk_dst_i) begin
    noticed <= sent;
    since_q <= (since == 2'd3) ? 2'd3 : since + 2'd1;
    if (rst_dst_n && pulse_out) received <= received + 4'd1;
  end

  always_comb begin
    // The output is high for the one clock before the third destination clock edge, and only then.
    if (rst_dst_n) Pulse_A: assert (pulse_out == (since == 2'd2));
    Once_A: assert (sent == received + 4'(since != 2'd3));
    // Facts about the synchronizer that the proof needs
    Chain_A: assert (dut.toggle_q == sent[0] &&
                     dut.u_sync.meta_q == (sent[0] ^ (since == 2'd0)) &&
                     dut.u_sync.sync_q == (sent[0] ^ (since < 2'd2)) &&
                     dut.toggle_dst_q == (sent[0] ^ (since != 2'd3)));
    Reset_A: assert ((rst_src_n && rst_dst_n) || sent == 4'd0);
    Three_C: cover (received == 4'd3);
  end

endmodule
