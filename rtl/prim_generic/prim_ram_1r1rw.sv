// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// RAM with one read port and one read/write port, 32 bits wide. Simulation model.
//
// The contents come from +firmware=<file> if given, with one 32-bit hex word per line. Otherwise
// they are left to the simulator.

module prim_ram_1r1rw #(
  parameter int unsigned  Depth     = 1024,  // 32-bit words
  localparam int unsigned AddrWidth = $clog2(Depth)
) (
  input  logic                 clk_i,

  // Port A, read only
  input  logic                 a_req_i,
  input  logic [AddrWidth-1:0] a_addr_i,
  output logic [31:0]          a_rdata_o,

  // Port B
  input  logic                 b_req_i,
  input  logic [3:0]           b_we_i,
  input  logic [AddrWidth-1:0] b_addr_i,
  input  logic [31:0]          b_wdata_i,
  output logic [31:0]          b_rdata_o
);

  logic [31:0] mem [Depth];

  always_ff @(posedge clk_i) begin
    if (a_req_i) begin
      a_rdata_o <= mem[a_addr_i];
    end
  end

  // Not always_ff, because the initial block below also writes to the memory.
  always @(posedge clk_i) begin
    if (b_req_i) begin
      for (int unsigned i = 0; i < 4; i++) begin
        if (b_we_i[i]) begin
          mem[b_addr_i][8*i+:8] <= b_wdata_i[8*i+:8];
        end
      end
      if (b_we_i == '0) begin
        b_rdata_o <= mem[b_addr_i];
      end
    end
  end

  initial begin
    string file;
    if ($value$plusargs("firmware=%s", file)) begin
      $readmemh(file, mem);
    end
  end

endmodule
