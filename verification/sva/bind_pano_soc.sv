// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Attaches the protocol checkers to the design. Used in simulation only.

bind ahb_demux ahb_lite_props u_ahb_lite_props (
  .clk_i,
  .rst_ni,
  .req_i,
  .rsp_i(rsp_o)
);

bind pano_soc apb_props u_apb_props (
  .clk_i,
  .rst_ni,
  .req_i(apb_req),
  .rsp_i(apb_rsp)
);

bind prim_fifo_sync fifo_props #(
  .Depth     (Depth),
  .CountWidth(CountWidth)
) u_fifo_props (
  .clk_i,
  .rst_ni,
  .clear_i,
  .push_i,
  .pop_i,
  .empty_o,
  .full_o,
  .count_o
);

bind eth_rx eth_rx_props #(
  .AddrWidth(WordWidth + 1)
) u_eth_rx_props (
  .clk_i,
  .rst_ni,
  .full_i,
  .ram_we_o,
  .ram_addr_o,
  .done_o,
  .bad_o,
  .drop_o
);

bind eth_tx eth_tx_props u_eth_tx_props (
  .clk_i,
  .rst_ni,
  .mii_o
);

bind sdram_ctrl sdram_props #(
  .MinInitClocks(InitCycles > 5000 ? 5000 : InitCycles - 21)
) u_sdram_props (
  .clk_i,
  .rst_ni,
  .sdram_i(sdram_o)
);
