// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The whole board: the real top level with its memory chips and the Ethernet PHY's management side. The
// test drives the PHY's data pins.

module g1_board (
  output logic       eth_rxc_o,
  output logic       eth_txc_o,
  input  logic [5:0] mii_rx_i,     // {dv, er, d[3:0]}, changing on the falling edge
  output logic [4:0] mii_tx_o,     // {en, d[3:0]}
  output logic       uart_tx_o,
  output logic       link_o
);

  timeunit 1ns;
  timeprecision 1ps;

  logic clk_100 = 1'b0;

  initial begin
    eth_rxc_o = 1'b0;
    eth_txc_o = 1'b0;
  end

  always #5ns clk_100 = ~clk_100;
  always #20.003ns eth_rxc_o = ~eth_rxc_o;
  always #19.998ns eth_txc_o = ~eth_txc_o;

  // The pins change a little after the clock, as on the real chip.
  logic [4:0] mii_tx;
  assign #3ns mii_tx_o = mii_tx;

  logic refclk, phy_rst_n, mdc, phy_oe, phy_o;
  logic cs_n, sck, mosi, miso;
  tri1  mdio, hub_scl, hub_sda, audio_scl, audio_sda;
  tri1  [15:0] usb_data;

  assign mdio = phy_oe ? phy_o : 1'bz;

  phy_mdio u_phy (
    .mdc_i    (mdc),
    .mdio_i   (mdio),
    .mdio_oe_o(phy_oe),
    .mdio_o   (phy_o),
    .cable_i  (phy_rst_n),
    .link_o
  );

  spi_flash u_flash (
    .clk_i (refclk),
    .cs_ni (cs_n),
    .sck_i (sck),
    .mosi_i(mosi),
    .miso_o(miso)
  );

  logic        ck_p, ck_n, cke, ras_n, cas_n, we_n;
  logic [1:0]  ba;
  logic [11:0] addr;
  logic [3:0]  dm;
  wire  [3:0]  sdram_dqs;
  wire  [31:0] sdram_dq;

  lpddr_pins #(
    .BoardDelay(4ns)
  ) u_sdram (
    .ck_p_i(ck_p),
    .ck_n_i(ck_n),
    .cke_i (cke),
    .ras_ni(ras_n),
    .cas_ni(cas_n),
    .we_ni (we_n),
    .ba_i  (ba),
    .a_i   (addr),
    .dm_i  (dm),
    .dqs_io(sdram_dqs),
    .dq_io (sdram_dq)
  );

  pano_g1_top #(
    .RstHoldCycles(2000),
    .RstWaitCycles(500)
  ) u_dut (
    .clk_100_i   (clk_100),
    .button_i    (1'b0),
    .led_red_no  (),
    .led_green_no(),
    .led_blue_no (),
    .uart_rx_i   (1'b1),
    .uart_tx_o,
    .spi_cs_no   (cs_n),
    .spi_sck_o   (sck),
    .spi_mosi_o  (mosi),
    .spi_miso_i  (miso),
    .sdram_ck_p_o(ck_p),
    .sdram_ck_n_o(ck_n),
    .sdram_cke_o (cke),
    .sdram_ras_no(ras_n),
    .sdram_cas_no(cas_n),
    .sdram_we_no (we_n),
    .sdram_ba_o  (ba),
    .sdram_a_o   (addr),
    .sdram_dm_o  (dm),
    .sdram_dqs_io(sdram_dqs),
    .sdram_dq_io (sdram_dq),
    .vga_clk_o   (),
    .vga_blank_no(),
    .vga_hsync_no(),
    .vga_vsync_no(),
    .vga_r_o     (),
    .vga_g_o     (),
    .vga_b_o     (),
    .usb_clk_o   (),
    .usb_rst_no  (),
    .usb_cs_no   (),
    .usb_rd_no   (),
    .usb_wr_no   (),
    .usb_addr_o  (),
    .usb_data_io (usb_data),
    .usb_irq_i   (1'b1),
    .hub_clk_o   (),
    .hub_rst_no  (),
    .hub_scl_io  (hub_scl),
    .hub_sda_io  (hub_sda),
    .audio_mclk_o(),
    .audio_bclk_o(),
    .audio_lrc_o (),
    .audio_data_o(),
    .audio_scl_io(audio_scl),
    .audio_sda_io(audio_sda),
    .eth_refclk_o(refclk),
    .eth_rst_no  (phy_rst_n),
    .eth_mdc_o   (mdc),
    .eth_mdio_io (mdio),
    .eth_int_ni  (1'b1),
    .eth_led_ni  (~link_o),
    .eth_rxc_i   (eth_rxc_o),
    .eth_rxdv_i  (mii_rx_i[5]),
    .eth_rxer_i  (mii_rx_i[4]),
    .eth_rxd_i   (mii_rx_i[3:0]),
    .eth_txc_i   (eth_txc_o),
    .eth_txen_o  (mii_tx[4]),
    .eth_txer_o  (),
    .eth_txd_o   (mii_tx[3:0])
  );

endmodule
