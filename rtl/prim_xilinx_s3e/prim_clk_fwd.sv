// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Drives a clock out of a pin through a Spartan-3E double data rate output flop.

module prim_clk_fwd #(
  parameter bit Invert = 1'b0
) (
  input  logic clk_i,
  output logic clk_o
);

  logic clk_n;

  assign clk_n = ~clk_i;

  ODDR2 #(
    .DDR_ALIGNMENT("NONE"),
    .INIT         (1'b0),
    .SRTYPE       ("SYNC")
  ) u_oddr2 (
    .C0(clk_i),
    .C1(clk_n),
    .CE(1'b1),
    .D0(~Invert),
    .D1(Invert),
    .R (1'b0),
    .S (1'b0),
    .Q (clk_o)
  );

endmodule
