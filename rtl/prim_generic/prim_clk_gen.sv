// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Clock generator, simulation model. The 24 MHz output is only approximate: it runs at 25 MHz.

module prim_clk_gen (
  input  logic clk_100_i,
  output logic clk_100_o,  // in phase with clk_25_o
  output logic clk_25_o,
  output logic clk_24_o,
  output logic locked_o
);

  logic [3:0] cnt_q = '0;
  logic       locked_q = 1'b0;

  always_ff @(posedge clk_100_i) begin
    cnt_q <= cnt_q + 4'd1;
    if (cnt_q == '1) begin
      locked_q <= 1'b1;
    end
  end

  assign clk_100_o = clk_100_i;
  assign clk_25_o = cnt_q[1];
  assign clk_24_o = cnt_q[1];
  assign locked_o = locked_q;

endmodule
