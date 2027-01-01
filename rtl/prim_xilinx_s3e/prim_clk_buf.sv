// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Global clock buffer for Spartan-3E.

module prim_clk_buf (
  input  logic clk_i,
  output logic clk_o
);

  BUFG u_bufg (
    .I(clk_i),
    .O(clk_o)
  );

endmodule
