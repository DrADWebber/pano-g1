// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Pin interface to the KSZ8721BL 10/100 Ethernet PHY.
//
// This registers the MII signals in the PHY's own clock domains, runs the PHY reset and brings the
// status pins into the system clock domain. It is not a MAC: framing, CRC and buffering belong
// in the user IP or in a MAC added between the two.

module eth_mii_if #(
  parameter int unsigned RstHoldCycles = 25_000,
  parameter int unsigned RstWaitCycles = 25_000
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,

  // User side, system clock domain
  output logic                 ready_o,
  output logic                 led_no,
  output logic                 int_o,

  // User side, receive clock domain
  output logic                 clk_rx_o,
  output logic                 rst_rx_no,
  output pano_g1_pkg::mii_rx_t rx_o,

  // User side, transmit clock domain
  output logic                 clk_tx_o,
  output logic                 rst_tx_no,
  input  pano_g1_pkg::mii_tx_t tx_i,

  // PHY pins
  output logic                 eth_rst_no,
  input  logic                 eth_rxc_i,
  input  logic                 eth_rxdv_i,
  input  logic                 eth_rxer_i,
  input  logic [3:0]           eth_rxd_i,
  input  logic                 eth_txc_i,
  output logic                 eth_txen_o,
  output logic                 eth_txer_o,
  output logic [3:0]           eth_txd_o,
  input  logic                 eth_int_ni,
  input  logic                 eth_led_ni
);

  periph_rst_seq #(
    .HoldCycles(RstHoldCycles),
    .WaitCycles(RstWaitCycles)
  ) u_rst_seq (
    .clk_i,
    .rst_ni,
    .chip_rst_no(eth_rst_no),
    .ready_o
  );

  // Receive
  pano_g1_pkg::mii_rx_t rx_q;

  prim_clk_buf u_clk_buf_rx (
    .clk_i(eth_rxc_i),
    .clk_o(clk_rx_o)
  );

  prim_rst_sync u_rst_sync_rx (
    .clk_i (clk_rx_o),
    .rst_ni(rst_ni),
    .rst_no(rst_rx_no)
  );

  always_ff @(posedge clk_rx_o or negedge rst_rx_no) begin
    if (!rst_rx_no) begin
      rx_q <= '0;
    end else begin
      rx_q.dv <= eth_rxdv_i;
      rx_q.er <= eth_rxer_i;
      rx_q.d  <= eth_rxd_i;
    end
  end

  assign rx_o = rx_q;

  // Transmit
  pano_g1_pkg::mii_tx_t tx_q;

  prim_clk_buf u_clk_buf_tx (
    .clk_i(eth_txc_i),
    .clk_o(clk_tx_o)
  );

  prim_rst_sync u_rst_sync_tx (
    .clk_i (clk_tx_o),
    .rst_ni(rst_ni),
    .rst_no(rst_tx_no)
  );

  always_ff @(posedge clk_tx_o or negedge rst_tx_no) begin
    if (!rst_tx_no) begin
      tx_q <= '0;
    end else begin
      tx_q <= tx_i;
    end
  end

  assign eth_txen_o = tx_q.en;
  assign eth_txd_o  = tx_q.d;
  assign eth_txer_o = 1'b0;

  // Status
  prim_flop_2sync #(
    .Width(2)
  ) u_status_sync (
    .clk_i,
    .rst_ni,
    .d_i   ({eth_led_ni, ~eth_int_ni}),
    .q_o   ({led_no, int_o})
  );

endmodule
