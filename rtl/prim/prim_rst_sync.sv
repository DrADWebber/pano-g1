// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Reset synchronizer: asserts asynchronously and releases synchronously to clk_i.

module prim_rst_sync (
  input  logic clk_i,
  input  logic rst_ni,
  output logic rst_no
);

  prim_flop_2sync #(
    .Width     (1),
    .ResetValue(1'b0)
  ) u_sync (
    .clk_i,
    .rst_ni,
    .d_i   (1'b1),
    .q_o   (rst_no)
  );

endmodule
