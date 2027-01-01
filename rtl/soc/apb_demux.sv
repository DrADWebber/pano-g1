// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Connects one APB4 requester to several completers, each with 4 KB of address space. An access
// beyond the last completer returns an error.

module apb_demux #(
  parameter int unsigned NumDev = 3
) (
  input  pano_soc_pkg::apb_req_t              req_i,
  output pano_soc_pkg::apb_rsp_t              rsp_o,
  output pano_soc_pkg::apb_req_t [NumDev-1:0] dev_req_o,
  input  pano_soc_pkg::apb_rsp_t [NumDev-1:0] dev_rsp_i
);

  logic [NumDev-1:0] sel;

  for (genvar i = 0; i < NumDev; i++) begin : gen_dev
    assign sel[i] = (req_i.paddr[15:12] == 4'(i));

    always_comb begin
      dev_req_o[i]         = req_i;
      dev_req_o[i].psel    = req_i.psel & sel[i];
      dev_req_o[i].penable = req_i.penable & sel[i];
    end
  end

  always_comb begin
    rsp_o = '{pready: 1'b1, pslverr: req_i.psel & req_i.penable, prdata: '0};
    for (int unsigned i = 0; i < NumDev; i++) begin
      if (sel[i]) begin
        rsp_o = dev_rsp_i[i];
      end
    end
  end

endmodule
