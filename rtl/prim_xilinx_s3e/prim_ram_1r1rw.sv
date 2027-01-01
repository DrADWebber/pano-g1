// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// RAM with one read port and one read/write port, 32 bits wide, for Spartan-3E.
//
// Spartan-3E block RAMs have no byte write enables, so each byte lane has its own memory.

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

  for (genvar i = 0; i < 4; i++) begin : gen_lane
    (* ram_style = "block" *) logic [7:0] mem [Depth];

    always_ff @(posedge clk_i) begin
      if (a_req_i) begin
        a_rdata_o[8*i+:8] <= mem[a_addr_i];
      end
    end

    always_ff @(posedge clk_i) begin
      if (b_req_i) begin
        if (b_we_i[i]) begin
          mem[b_addr_i] <= b_wdata_i[8*i+:8];
        end else begin
          b_rdata_o[8*i+:8] <= mem[b_addr_i];
        end
      end
    end
  end

endmodule
