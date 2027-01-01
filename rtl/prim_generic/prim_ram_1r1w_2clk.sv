// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// RAM with a write port and a read port on separate clocks, 32 bits wide. Simulation model.
//
// Reading a word while it is being written gives an unknown value. Here that is the old word, the new
// one, or a mixture. With unrelated clocks, this only happens if both edges come at the same moment.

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

  logic [31:0] mem [Depth];

  always_ff @(posedge clk_w_i) begin
    if (w_en_i) begin
      mem[w_addr_i] <= w_data_i;
    end
  end

  always_ff @(posedge clk_r_i) begin
    if (r_en_i) begin
      r_data_o <= mem[r_addr_i];
      if (w_en_i && w_addr_i == r_addr_i) begin
        unique case ($urandom_range(2))
          0:       r_data_o <= w_data_i;
          1:       r_data_o <= mem[r_addr_i] ^ ((mem[r_addr_i] ^ w_data_i) & $urandom);
          default: ;
        endcase
      end
    end
  end

endmodule
