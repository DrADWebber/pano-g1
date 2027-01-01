// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Connects one AHB-Lite manager to several subordinates by address. An access that matches no
// subordinate gets the standard two-cycle error response.

module ahb_demux #(
  parameter int unsigned             NumDev = 2,
  parameter logic [NumDev-1:0][31:0] Base   = '0,
  parameter logic [NumDev-1:0][31:0] Mask   = '0
) (
  input  logic                               clk_i,
  input  logic                               rst_ni,

  input  pano_soc_pkg::ahb_req_t              req_i,
  output pano_soc_pkg::ahb_rsp_t              rsp_o,

  // hready_o is the shared HREADY input of the subordinates.
  output logic                               hready_o,
  output pano_soc_pkg::ahb_req_t [NumDev-1:0] dev_req_o,
  input  pano_soc_pkg::ahb_rsp_t [NumDev-1:0] dev_rsp_i
);

  logic [NumDev-1:0] sel, sel_q;  // address phase and data phase owners
  logic              active, miss, err_q, err_last_q;

  assign active = req_i.trans[1];
  assign miss   = active & ~|sel;

  for (genvar i = 0; i < NumDev; i++) begin : gen_dev
    assign sel[i] = active & ((req_i.addr & Mask[i]) == Base[i]);

    always_comb begin
      dev_req_o[i] = req_i;
      if (!sel[i]) begin
        dev_req_o[i].trans = pano_soc_pkg::HtransIdle;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      sel_q      <= '0;
      err_q      <= 1'b0;
      err_last_q <= 1'b0;
    end else begin
      err_last_q <= err_q & ~err_last_q;
      if (hready_o) begin
        sel_q <= sel;
        err_q <= miss;
      end
    end
  end

  always_comb begin
    rsp_o = '{ready: ~err_q | err_last_q, resp: err_q, rdata: '0};
    for (int unsigned i = 0; i < NumDev; i++) begin
      if (sel_q[i]) begin
        rsp_o = dev_rsp_i[i];
      end
    end
  end

  assign hready_o = rsp_o.ready;

endmodule
