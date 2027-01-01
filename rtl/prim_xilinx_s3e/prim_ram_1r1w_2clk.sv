// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// RAM with a write port and a read port on separate clocks, 32 bits wide. For Spartan-3E, using
// block RAM.
//
// Reading a word while it is being written gives an unknown value.

module prim_ram_1r1w_2clk #(
  parameter int unsigned Depth      = 512,  // 32-bit words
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

  (* ram_style = "block" *) logic [31:0] mem [Depth];

  always_ff @(posedge clk_w_i) begin
    if (w_en_i) begin
      mem[w_addr_i] <= w_data_i;
    end
  end

  always_ff @(posedge clk_r_i) begin
    if (r_en_i) begin
      r_data_o <= mem[r_addr_i];
    end
  end

endmodule
