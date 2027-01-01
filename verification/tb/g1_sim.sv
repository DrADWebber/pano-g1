// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The CPU subsystem starting from the boot ROM, with the flash and SDRAM chips attached. All clocks are the same
// here, for speed. The MAC's block tests use unrelated clocks.
//
// Erase and program times are the real worst cases (3 s and 5 ms) divided by 100, to match
// loader_sim.hex.

module g1_sim (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  logic       uart_rx_i,
  output logic       uart_tx_o,
  output logic [2:0] gpio_o,
  input  logic       button_i,
  input  logic       cable_i,
  output logic       link_o,
  input  logic       rx_dv_i,
  input  logic [3:0] rx_d_i,
  output logic       tx_en_o,
  output logic [3:0] tx_d_o,

  // Colours of the display, one pixel per clock while visible is 1
  output logic [23:0] vga_rgb_o,
  output logic        vga_visible_o,
  output logic        vga_vsync_no
);

  logic                 cs_n, sck, mosi, miso;
  pano_g1_pkg::mii_tx_t eth_tx;

  // The board's MDIO line, with its pull-up
  logic                  mdc, mdio, phy_oe, phy_o;
  pano_g1_pkg::pad_out_t soc_mdio;

  assign mdio = soc_mdio.oe ? soc_mdio.o : (phy_oe ? phy_o : 1'b1);

  phy_mdio u_phy (
    .mdc_i    (mdc),
    .mdio_i   (mdio),
    .mdio_oe_o(phy_oe),
    .mdio_o   (phy_o),
    .cable_i,
    .link_o
  );

  // Both sides driving the line at once would damage real pins.
  always @(posedge clk_i) begin
    if (rst_ni && soc_mdio.oe && phy_oe) $fatal(1, "two drivers on MDIO");
  end

  // The display's picture, as it goes to the DAC
  pano_g1_pkg::vga_req_t vga_req;
  pano_g1_pkg::rgb_t     vga_rgb, vga_pins;
  logic                  vga_active, vga_hsync_n;

  assign vga_rgb_o = vga_pins;

  vga_ctrl u_vga (
    .clk_i,
    .rst_ni,
    .req_o       (vga_req),
    .rgb_i       (vga_active ? vga_rgb : '0),
    .vga_rgb_o   (vga_pins),
    .vga_blank_no(vga_visible_o),
    .vga_hsync_no(vga_hsync_n),
    .vga_vsync_no
  );

  logic unused_vga;
  assign unused_vga = vga_hsync_n;

  pano_g1_pkg::sdram_req_t sdram;
  logic [63:0]             sdram_rdata;

  pano_soc u_soc (
    .clk_i,
    .rst_ni,
    .uart_rx_i,
    .uart_tx_o,
    .gpio_o,
    .gpio_i      (button_i),
    .spi_cs_no   (cs_n),
    .spi_sck_o   (sck),
    .spi_mosi_o  (mosi),
    .spi_miso_i  (miso),
    .eth_ready_i (1'b1),
    .eth_led_ni  (1'b1),
    .eth_int_i   (1'b0),
    .eth_mdc_o   (mdc),
    .eth_mdio_o  (soc_mdio),
    .eth_mdio_i  (mdio),
    .clk_eth_rx_i(clk_i),
    .eth_rx_i    ('{dv: rx_dv_i & link_o, er: 1'b0, d: rx_d_i}),
    .clk_eth_tx_i(clk_i),
    .eth_tx_o    (eth_tx),
    .vga_req_i    (vga_req),
    .vga_rgb_o    (vga_rgb),
    .vga_active_o (vga_active),
    .audio_o      (),
    .audio_scl_o  (),
    .audio_scl_i  (1'b1),
    .audio_sda_o  (),
    .audio_sda_i  (1'b1),
    .usb_ready_i  (1'b0),
    .usb_req_o    (),
    .usb_rsp_i    ('0),
    .usb_irq_ni   (1'b1),
    .hub_scl_o    (),
    .hub_scl_i    (1'b1),
    .hub_sda_o    (),
    .hub_sda_i    (1'b1),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model u_sdram (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

  assign tx_en_o = eth_tx.en;
  assign tx_d_o  = eth_tx.d;

  spi_flash #(
    .EraseClocks  (750_000),
    .ProgramClocks(1_250)
  ) u_flash (
    .clk_i,
    .cs_ni (cs_n),
    .sck_i (sck),
    .mosi_i(mosi),
    .miso_o(miso)
  );

endmodule
