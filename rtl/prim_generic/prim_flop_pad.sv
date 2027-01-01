// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Registers for output pins, one for each pin. Simulation model.

module prim_flop_pad #(
  parameter int unsigned        Width = 1,
  parameter logic [Width-1:0]   Init  = '0   // value at power-on
) (
  input  logic             clk_i,
  input  logic [Width-1:0] d_i,
  output logic [Width-1:0] q_o
);

  logic [Width-1:0] q = Init;

  always_ff @(posedge clk_i) begin
    q <= d_i;
  end

  assign q_o = q;

endmodule
