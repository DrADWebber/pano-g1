// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Each transfer reaches only the device that owns the address, and gets that device's response. A
// transfer that nobody owns gets a two-cycle error. The map is the one in pano_soc.

module fv_ahb_demux (
  input logic                         clk_i,
  input pano_soc_pkg::ahb_req_t       req_i,
  input pano_soc_pkg::ahb_rsp_t [2:0] dev_rsp_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  localparam logic [2:0][31:0] Base = {pano_soc_pkg::ApbBase, pano_soc_pkg::RomBase,
                                       pano_soc_pkg::RamBase};
  localparam logic [2:0][31:0] Mask = {pano_soc_pkg::ApbMask, pano_soc_pkg::RomMask,
                                       pano_soc_pkg::RamMask};

  pano_soc_pkg::ahb_rsp_t       rsp;
  pano_soc_pkg::ahb_req_t [2:0] dev_req;
  logic                         hready;

  ahb_demux #(
    .NumDev(3),
    .Base  (Base),
    .Mask  (Mask)
  ) dut (
    .clk_i,
    .rst_ni   (rst_n),
    .req_i,
    .rsp_o    (rsp),
    .hready_o (hready),
    .dev_req_o(dev_req),
    .dev_rsp_i
  );

  // Who should answer: 0 to 2 a device, 3 nobody
  function automatic logic [1:0] target(logic [31:0] addr);
    if (addr < 32'h1000_0000) return 2'd0;
    if (addr < 32'h2000_0000) return 2'd1;
    if (addr >= 32'h4000_0000 && addr < 32'h4001_0000) return 2'd2;
    return 2'd3;
  endfunction

  logic       active, second;    // a transfer is in its data phase; second cycle of an error
  logic [1:0] owner;

  for (genvar i = 0; i < 3; i++) begin : gen_dev
    always @(posedge clk_i) begin
      if (rst_n) begin
        Select_A: assert (dev_req[i].trans[1] == (req_i.trans[1] && target(req_i.addr) == 2'(i)));
        if (dev_req[i].trans[1]) Pass_A: assert (dev_req[i] == req_i);
        Owner_A: assert (dut.sel_q[i] == (active && owner == 2'(i)));   // the proof needs this
        if (active && owner == 2'(i)) Response_A: assert (rsp == dev_rsp_i[i]);
      end
    end
  end

  always @(posedge clk_i) begin
    if (!rst_n) begin
      active <= 1'b0;
      second <= 1'b0;
    end else if (hready) begin
      active <= req_i.trans[1];
      owner  <= target(req_i.addr);
      second <= 1'b0;
    end else begin
      second <= active & (owner == 2'd3);
    end

    if (rst_n) begin
      Ready_A: assert (hready == rsp.ready);
      if (!active) Idle_A: assert (rsp.ready && !rsp.resp);
      if (active && owner == 2'd3) Error_A: assert (rsp.resp && rsp.ready == second);
      Miss_A: assert (dut.err_q == (active && owner == 2'd3) && (!dut.err_q || dut.err_last_q == second));
      Error_C: cover (active && owner == 2'd3 && second && req_i.trans[1]);
    end
  end

endmodule
