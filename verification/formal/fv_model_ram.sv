// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Takes the place of prim_ram_1r1w_2clk in proofs. A word that is read while it is written has any value.

module prim_ram_1r1w_2clk #(
  parameter int unsigned Depth      = 512,
  localparam int unsigned AddrWidth = $clog2(Depth)
) (
  input  logic                 clk_w_i,
  input  logic                 w_en_i,
  input  logic [AddrWidth-1:0] w_addr_i,
  input  logic [31:0]          w_data_i,

  input  logic                 clk_r_i,
  input  logic                 r_en_i,
  input  logic [AddrWidth-1:0] r_addr_i,
  output logic [31:0]          r_data_o
);

  logic [31:0] any;            // not driven, so the engine tries every value
  logic [31:0] mem [Depth];

  always_ff @(posedge clk_w_i) begin
    if (w_en_i) mem[w_addr_i] <= w_data_i;
  end

  always_ff @(posedge clk_r_i) begin
    if (r_en_i) r_data_o <= (w_en_i && w_addr_i == r_addr_i) ? any : mem[r_addr_i];
  end

endmodule
