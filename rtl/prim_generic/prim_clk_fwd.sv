// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Drives a clock out of a pin, simulation model.

module prim_clk_fwd #(
  parameter bit Invert = 1'b0
) (
  input  logic clk_i,
  output logic clk_o
);

  assign clk_o = Invert ? ~clk_i : clk_i;

endmodule
