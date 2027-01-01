// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Global clock buffer, simulation model.

module prim_clk_buf (
  input  logic clk_i,
  output logic clk_o
);

  assign clk_o = clk_i;

endmodule
