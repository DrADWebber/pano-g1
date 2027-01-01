// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// AHB-Lite subordinate for one port of a ROM. Reads take one cycle. Writes, and reads beyond the
// end of the ROM, return an error.

module ahb_rom #(
  parameter int unsigned Depth     = 2048,  // 32-bit words
  localparam int unsigned AddrWidth = $clog2(Depth)
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  logic                   hready_i,
  input  pano_soc_pkg::ahb_req_t req_i,
  output pano_soc_pkg::ahb_rsp_t rsp_o,

  output logic                   rom_req_o,
  output logic [AddrWidth-1:0]   rom_addr_o,
  input  logic [31:0]            rom_rdata_i
);

  localparam logic [27:0] SizeBytes = 28'(Depth * 4);

  logic accept, good;
  logic err_q, err_last_q;

  assign accept     = hready_i & req_i.trans[1];
  assign good       = (req_i.addr[27:0] < SizeBytes) & ~req_i.write;
  assign rom_req_o  = accept & good;
  assign rom_addr_o = req_i.addr[2+:AddrWidth];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      err_q      <= 1'b0;
      err_last_q <= 1'b0;
    end else begin
      err_last_q <= err_q & ~err_last_q;
      if (hready_i) begin
        err_q <= accept & ~good;
      end
    end
  end

  assign rsp_o.ready = ~err_q | err_last_q;
  assign rsp_o.resp  = err_q;
  assign rsp_o.rdata = rom_rdata_i;

  logic unused_req;
  assign unused_req = ^{req_i.addr[31:28], req_i.addr[1:0], req_i.trans[0], req_i.size,
                        req_i.wdata};

endmodule
