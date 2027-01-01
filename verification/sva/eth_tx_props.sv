// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// IEEE 802.3 asks for at least 96 bit times between frames.

module eth_tx_props (
  input logic                 clk_i,
  input logic                 rst_ni,
  input pano_g1_pkg::mii_tx_t mii_o
);

  logic armed = 1'b0;
  always @(posedge clk_i) if (!rst_ni) armed <= 1'b1;

  int unsigned gap = 24;
  always @(posedge clk_i) begin
    if (!rst_ni) gap <= 24;
    else gap <= mii_o.en ? 0 : gap + 1;
  end

  FrameGap_A: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
    $rose(mii_o.en) |-> gap >= 24);

  IdleData_A: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
    !mii_o.en |-> mii_o.d == '0);

endmodule
