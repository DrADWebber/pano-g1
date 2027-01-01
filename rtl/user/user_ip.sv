// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The IP that this board connects to the world: the CPU subsystem, and a VGA test picture for as long
// as software has not turned the display on.
//
// The CPU is not connected to USB yet.

module user_ip #(
  parameter int unsigned RamBytes    = 16 * 1024,
  parameter              RomInitFile = "",
  parameter logic [7:0]  Machine     = 8'd0   // see pano_soc_pkg::machine_e
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // VGA: return the colour one clock after the request.
  input  pano_g1_pkg::vga_req_t vga_req_i,
  output pano_g1_pkg::rgb_t     vga_rgb_o,

  // USB host controller
  input  logic                  usb_ready_i,
  output pano_g1_pkg::usb_req_t usb_req_o,
  input  pano_g1_pkg::usb_rsp_t usb_rsp_i,
  input  logic                  usb_irq_i,

  // USB hub I2C, open drain
  output pano_g1_pkg::pad_out_t hub_scl_o,
  input  logic                  hub_scl_i,
  output pano_g1_pkg::pad_out_t hub_sda_o,
  input  logic                  hub_sda_i,

  // Ethernet, system clock domain
  input  logic                  eth_ready_i,
  input  logic                  eth_led_ni,
  input  logic                  eth_int_i,
  output logic                  eth_mdc_o,
  output pano_g1_pkg::pad_out_t eth_mdio_o,
  input  logic                  eth_mdio_i,

  // Ethernet, receive clock domain
  input  logic                  clk_eth_rx_i,
  input  logic                  rst_eth_rx_ni,
  input  pano_g1_pkg::mii_rx_t  eth_rx_i,

  // Ethernet, transmit clock domain
  input  logic                  clk_eth_tx_i,
  input  logic                  rst_eth_tx_ni,
  output pano_g1_pkg::mii_tx_t  eth_tx_o,

  // SDRAM
  output pano_g1_pkg::sdram_req_t sdram_o,
  input  logic [63:0]             sdram_rdata_i,

  // Sound codec
  output pano_g1_pkg::audio_t   audio_o,
  output pano_g1_pkg::pad_out_t audio_scl_o,
  input  logic                  audio_scl_i,
  output pano_g1_pkg::pad_out_t audio_sda_o,
  input  logic                  audio_sda_i,

  // SPI flash
  output logic                  spi_cs_no,
  output logic                  spi_sck_o,
  output logic                  spi_mosi_o,
  input  logic                  spi_miso_i,

  // Front panel and debug
  input  logic                  button_i,
  output pano_g1_pkg::led_t     led_o,
  input  logic                  uart_rx_i,
  output logic                  uart_tx_o
);

  logic [2:0]        gpo;
  logic              vga_active;
  pano_g1_pkg::rgb_t soc_rgb, test_rgb;

  pano_soc #(
    .RamBytes   (RamBytes),
    .RomInitFile(RomInitFile),
    .Machine    (pano_soc_pkg::machine_e'(Machine)),
    .NumGpo     (3),
    .NumGpi     (1)
  ) u_soc (
    .clk_i,
    .rst_ni,
    .uart_rx_i,
    .uart_tx_o,
    .gpio_o   (gpo),
    .gpio_i   (button_i),
    .spi_cs_no,
    .spi_sck_o,
    .spi_mosi_o,
    .spi_miso_i,
    .eth_ready_i,
    .eth_led_ni,
    .eth_int_i,
    .eth_mdc_o,
    .eth_mdio_o,
    .eth_mdio_i,
    .clk_eth_rx_i,
    .eth_rx_i,
    .clk_eth_tx_i,
    .eth_tx_o,
    .vga_req_i,
    .vga_rgb_o   (soc_rgb),
    .vga_active_o(vga_active),
    .audio_o,
    .audio_scl_o,
    .audio_scl_i,
    .audio_sda_o,
    .audio_sda_i,
    .usb_ready_i,
    .usb_req_o,
    .usb_rsp_i,
    .usb_irq_ni   (usb_irq_i),       // active low, unless software changes the chip's setting
    .hub_scl_o,
    .hub_scl_i,
    .hub_sda_o,
    .hub_sda_i,
    .sdram_o,
    .sdram_rdata_i
  );

  assign led_o = '{r: gpo[0], g: gpo[1], b: gpo[2]};

  vga_test_pattern u_vga_test_pattern (
    .clk_i,
    .rst_ni,
    .vga_req_i,
    .vga_rgb_o(test_rgb)
  );

  assign vga_rgb_o = vga_active ? soc_rgb : test_rgb;

  logic unused_signals;
  assign unused_signals = ^{rst_eth_rx_ni, rst_eth_tx_ni};

endmodule
