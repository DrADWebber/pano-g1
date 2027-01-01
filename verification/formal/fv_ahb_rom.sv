// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The ROM answers reads inside it without waiting, and everything else with an error of two clocks.

module fv_ahb_rom (
  input logic                   clk_i,
  input logic                   other_ready_i,
  input logic                   mine_i,
  input pano_soc_pkg::ahb_req_t req_i,
  input logic [31:0]            rdata_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  localparam int unsigned Depth = 2048;

  pano_soc_pkg::ahb_req_t req;
  pano_soc_pkg::ahb_rsp_t rsp;
  logic                   hready, rom_req;
  logic [10:0]            rom_addr;
  logic                   owner, bad, second;

  always_comb begin
    req = req_i;
    if (!mine_i) req.trans = pano_soc_pkg::HtransIdle;
  end
  assign hready = owner ? rsp.ready : other_ready_i;

  ahb_rom #(
    .Depth(Depth)
  ) dut (
    .clk_i,
    .rst_ni     (rst_n),
    .hready_i   (hready),
    .req_i      (req),
    .rsp_o      (rsp),
    .rom_req_o  (rom_req),
    .rom_addr_o (rom_addr),
    .rom_rdata_i(rdata_i)
  );

  always @(posedge clk_i) begin
    if (!rst_n) begin
      owner  <= 1'b0;
      bad    <= 1'b0;
      second <= 1'b0;
    end else begin
      if (hready) begin
        owner <= req.trans[1];
        bad   <= req.write | (req.addr[27:0] >= 28'(4 * Depth));
      end
      second <= owner & bad & ~hready;
      if (!owner) Quiet_A: assert (rsp.ready && !rsp.resp);
      if (owner && !bad) Good_A: assert (rsp.ready && !rsp.resp && rsp.rdata == rdata_i);
      if (owner && bad) Error_A: assert (rsp.resp && rsp.ready == second);
      // The ROM is read in the clock before, at the right place
      if (hready && req.trans[1] && !req.write && req.addr[27:0] < 28'(4 * Depth)) begin
        Fetch_A: assert (rom_req && rom_addr == req.addr[12:2]);
      end
      Error_C: cover (owner && bad && second);
    end
  end

endmodule
