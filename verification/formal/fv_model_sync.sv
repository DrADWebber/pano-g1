// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Takes the place of prim_flop_2sync in proofs with two clocks. A flip-flop whose input changes at its clock
// edge can settle either way. So whenever the input has changed since the last edge, this one takes the old or
// the new value, separately for each bit and each synchronizer. That also allows for any delay of the wires
// of up to one clock.

module prim_flop_2sync #(
  parameter int unsigned      Width      = 1,
  parameter logic [Width-1:0] ResetValue = '0
) (
  input  logic             clk_i,
  input  logic             rst_ni,
  input  logic [Width-1:0] d_i,
  output logic [Width-1:0] q_o
);

  logic [Width-1:0] late;      // not driven, so the engine tries every value. Used once only
  logic [Width-1:0] last_q, meta_q, sync_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      last_q <= ResetValue;
      meta_q <= ResetValue;
      sync_q <= ResetValue;
    end else begin
      last_q <= d_i;
      for (int i = 0; i < Width; i++) meta_q[i] <= late[i] ? last_q[i] : d_i[i];
      sync_q <= meta_q;
    end
  end

  assign q_o = sync_q;

endmodule
