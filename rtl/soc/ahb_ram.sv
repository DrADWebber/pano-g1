// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// AHB-Lite access to one port of a synchronous RAM.
//
// There are no wait states, except for a read straight after a write: the write data uses the RAM
// port in the cycle when the read would start, so that read takes one extra cycle.

module ahb_ram #(
  parameter int unsigned  Depth     = 1024,  // 32-bit words
  localparam int unsigned AddrWidth = $clog2(Depth)
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic                   hready_i,
  input  pano_soc_pkg::ahb_req_t req_i,
  output pano_soc_pkg::ahb_rsp_t rsp_o,

  output logic                   ram_req_o,
  output logic [3:0]             ram_we_o,
  output logic [AddrWidth-1:0]   ram_addr_o,
  output logic [31:0]            ram_wdata_o,
  input  logic [31:0]            ram_rdata_i
);

  // Accesses beyond the end of the RAM return an error.
  localparam logic [27:0] SizeBytes = 28'(Depth * 4);

  logic                 accept, in_range;
  logic                 read_start;
  logic                 write_q, retry_q, err_q, err_last_q;
  logic [AddrWidth-1:0] addr_q;
  logic [3:0]           strb_q;

  assign in_range   = (req_i.addr[27:0] < SizeBytes);
  assign accept     = hready_i & req_i.trans[1];
  assign read_start = accept & in_range & ~req_i.write;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      write_q    <= 1'b0;
      retry_q    <= 1'b0;
      err_q      <= 1'b0;
      err_last_q <= 1'b0;
      addr_q     <= '0;
      strb_q     <= '0;
    end else begin
      write_q    <= accept & in_range & req_i.write;
      retry_q    <= read_start & write_q;
      err_last_q <= err_q & ~err_last_q;
      if (accept) begin
        err_q  <= ~in_range;
        addr_q <= req_i.addr[2+:AddrWidth];
        strb_q <= pano_soc_pkg::size_to_strb(req_i.size, req_i.addr[1:0]);
      end else if (hready_i) begin
        err_q <= 1'b0;
      end
    end
  end

  always_comb begin
    ram_req_o  = read_start;
    ram_we_o   = '0;
    ram_addr_o = req_i.addr[2+:AddrWidth];
    if (write_q) begin
      ram_req_o  = 1'b1;
      ram_we_o   = strb_q;
      ram_addr_o = addr_q;
    end else if (retry_q) begin
      ram_req_o  = 1'b1;
      ram_addr_o = addr_q;
    end
  end

  assign ram_wdata_o = req_i.wdata;
  assign rsp_o.ready = ~retry_q & (~err_q | err_last_q);
  assign rsp_o.resp  = err_q;
  assign rsp_o.rdata = ram_rdata_i;

  logic unused_req;
  assign unused_req = ^{req_i.addr[31:28], req_i.trans[0]};

endmodule
