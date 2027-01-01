// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// ROM with two read ports, 32 bits wide. Simulation model.
//
// The contents come from +rom=<file> if given, otherwise from MemInitFile. The file holds one
// 32-bit hex word per line.

module prim_rom_2r #(
  parameter int unsigned Depth       = 2048,  // 32-bit words
  parameter              MemInitFile = "",
  localparam int unsigned AddrWidth  = $clog2(Depth)
) (
  input  logic                 clk_i,

  input  logic                 a_req_i,
  input  logic [AddrWidth-1:0] a_addr_i,
  output logic [31:0]          a_rdata_o,

  input  logic                 b_req_i,
  input  logic [AddrWidth-1:0] b_addr_i,
  output logic [31:0]          b_rdata_o
);

  logic [31:0] mem [Depth];

  always_ff @(posedge clk_i) begin
    if (a_req_i) begin
      a_rdata_o <= mem[a_addr_i];
    end
  end

  always_ff @(posedge clk_i) begin
    if (b_req_i) begin
      b_rdata_o <= mem[b_addr_i];
    end
  end

  initial begin
    string file;
    if ($value$plusargs("rom=%s", file)) begin
      $readmemh(file, mem);
    end else if (MemInitFile != "") begin
      $readmemh(MemInitFile, mem);
    end
  end

endmodule
