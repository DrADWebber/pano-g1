// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Top level for the Pano Logic G1 (XC3S1600E-FG320).
//
// Owns every pin, the clocks and the resets, and connects the peripheral wrappers to user_ip. The
// clock generator chip is not used, and neither is the codec's recording side, so their pins are not listed
// here. ISE leaves unlisted pins as inputs with weak pull-downs.

module pano_g1_top #(
  // Length of each step of the external chip resets, in 25 MHz cycles. Shortened in simulation.
  // The PHY's reset pin has an RC filter, so it needs a long pulse.
  parameter int unsigned RstHoldCycles = 250_000,
  parameter int unsigned RstWaitCycles = 50_000,
  parameter int unsigned RamBytes      = 16 * 1024,
  parameter              RomInitFile   = "",
  parameter logic [7:0]  Machine       = 8'd0   // see pano_soc_pkg::machine_e
) (
  input  logic        clk_100_i,

  // Front panel and debug
  input  logic        button_i,
  output logic        led_red_no,
  output logic        led_green_no,
  output logic        led_blue_no,
  input  logic        uart_rx_i,
  output logic        uart_tx_o,

  // SPI flash (M25P80). The FPGA loads itself from it, then these are ordinary pins.
  output logic        spi_cs_no,
  output logic        spi_sck_o,
  output logic        spi_mosi_o,
  input  logic        spi_miso_i,

  // SDRAM (MT46H8M32LF). Its chip select is always active on the board.
  output logic        sdram_ck_p_o,
  output logic        sdram_ck_n_o,
  output logic        sdram_cke_o,
  output logic        sdram_ras_no,
  output logic        sdram_cas_no,
  output logic        sdram_we_no,
  output logic [1:0]  sdram_ba_o,
  output logic [11:0] sdram_a_o,
  output logic [3:0]  sdram_dm_o,
  inout  wire  [3:0]  sdram_dqs_io,
  inout  wire  [31:0] sdram_dq_io,

  // VGA
  output logic        vga_clk_o,
  output logic        vga_blank_no,
  output logic        vga_hsync_no,
  output logic        vga_vsync_no,
  output logic [7:0]  vga_r_o,
  output logic [7:0]  vga_g_o,
  output logic [7:0]  vga_b_o,

  // USB host controller (ISP1760)
  output logic        usb_clk_o,
  output logic        usb_rst_no,
  output logic        usb_cs_no,
  output logic        usb_rd_no,
  output logic        usb_wr_no,
  output logic [17:1] usb_addr_o,
  inout  wire  [15:0] usb_data_io,
  input  logic        usb_irq_i,

  // USB hub (USB2513)
  output logic        hub_clk_o,
  output logic        hub_rst_no,
  inout  wire         hub_scl_io,
  inout  wire         hub_sda_io,

  // Sound codec (WM8750BL)
  output logic        audio_mclk_o,
  output logic        audio_bclk_o,
  output logic        audio_lrc_o,
  output logic        audio_data_o,
  inout  wire         audio_scl_io,
  inout  wire         audio_sda_io,

  // Ethernet PHY (KSZ8721BL)
  output logic        eth_refclk_o,
  output logic        eth_rst_no,
  output logic        eth_mdc_o,
  inout  wire         eth_mdio_io,
  input  logic        eth_int_ni,
  input  logic        eth_led_ni,
  input  logic        eth_rxc_i,
  input  logic        eth_rxdv_i,
  input  logic        eth_rxer_i,
  input  logic [3:0]  eth_rxd_i,
  input  logic        eth_txc_i,
  output logic        eth_txen_o,
  output logic        eth_txer_o,
  output logic [3:0]  eth_txd_o
);

  //////////////////////
  // Clocks and reset //
  //////////////////////

  logic clk_sys, clk_24, clk_100, locked;
  logic rst_sys_n, rst_24_n;

  prim_clk_gen u_clk_gen (
    .clk_100_i,
    .clk_100_o(clk_100),
    .clk_25_o (clk_sys),
    .clk_24_o (clk_24),
    .locked_o (locked)
  );

  prim_rst_sync u_rst_sync_sys (
    .clk_i (clk_sys),
    .rst_ni(locked),
    .rst_no(rst_sys_n)
  );

  prim_rst_sync u_rst_sync_24 (
    .clk_i (clk_24),
    .rst_ni(locked),
    .rst_no(rst_24_n)
  );

  // The ISP1760 needs 12 MHz: half of the hub clock.
  logic clk_12_q;

  always_ff @(posedge clk_24 or negedge rst_24_n) begin
    if (!rst_24_n) begin
      clk_12_q <= 1'b0;
    end else begin
      clk_12_q <= ~clk_12_q;
    end
  end

  assign usb_clk_o = clk_12_q;

  prim_clk_fwd u_clk_fwd_hub (
    .clk_i(clk_24),
    .clk_o(hub_clk_o)
  );

  prim_clk_fwd u_clk_fwd_eth (
    .clk_i(clk_sys),
    .clk_o(eth_refclk_o)
  );

  // Inverted, so that the DAC samples in the middle of each pixel.
  prim_clk_fwd #(
    .Invert(1'b1)
  ) u_clk_fwd_vga (
    .clk_i(clk_sys),
    .clk_o(vga_clk_o)
  );

  /////////
  // VGA //
  /////////

  pano_g1_pkg::vga_req_t vga_req;
  pano_g1_pkg::rgb_t     vga_rgb_user, vga_rgb_pins;

  vga_ctrl u_vga_ctrl (
    .clk_i       (clk_sys),
    .rst_ni      (rst_sys_n),
    .req_o       (vga_req),
    .rgb_i       (vga_rgb_user),
    .vga_rgb_o   (vga_rgb_pins),
    .vga_blank_no,
    .vga_hsync_no,
    .vga_vsync_no
  );

  assign vga_r_o = vga_rgb_pins.r;
  assign vga_g_o = vga_rgb_pins.g;
  assign vga_b_o = vga_rgb_pins.b;

  /////////
  // USB //
  /////////

  logic                  usb_ready, usb_irq;
  pano_g1_pkg::usb_req_t usb_req;
  pano_g1_pkg::usb_rsp_t usb_rsp;
  logic [15:0]           usb_wdata;
  logic                  usb_data_oe;
  pano_g1_pkg::pad_out_t hub_scl, hub_sda;

  usb_host_if #(
    .RstHoldCycles(RstHoldCycles),
    .RstWaitCycles(RstWaitCycles)
  ) u_usb_host_if (
    .clk_i        (clk_sys),
    .rst_ni       (rst_sys_n),
    .ready_o      (usb_ready),
    .req_i        (usb_req),
    .rsp_o        (usb_rsp),
    .irq_o        (usb_irq),
    .usb_rst_no,
    .usb_cs_no,
    .usb_rd_no,
    .usb_wr_no,
    .usb_addr_o,
    .usb_data_o   (usb_wdata),
    .usb_data_oe_o(usb_data_oe),
    .usb_data_i   (usb_data_io),
    .usb_irq_i,
    .hub_rst_no
  );

  assign usb_data_io = usb_data_oe ? usb_wdata : 'z;
  assign hub_scl_io  = hub_scl.oe ? hub_scl.o : 1'bz;
  assign hub_sda_io  = hub_sda.oe ? hub_sda.o : 1'bz;

  //////////////
  // Ethernet //
  //////////////

  logic                  eth_ready, eth_led_n, eth_int;
  logic                  clk_eth_rx, rst_eth_rx_n;
  logic                  clk_eth_tx, rst_eth_tx_n;
  pano_g1_pkg::mii_rx_t  eth_rx;
  pano_g1_pkg::mii_tx_t  eth_tx;
  pano_g1_pkg::pad_out_t eth_mdio;

  eth_mii_if #(
    .RstHoldCycles(RstHoldCycles),
    .RstWaitCycles(RstWaitCycles)
  ) u_eth_mii_if (
    .clk_i     (clk_sys),
    .rst_ni    (rst_sys_n),
    .ready_o   (eth_ready),
    .led_no    (eth_led_n),
    .int_o     (eth_int),
    .clk_rx_o  (clk_eth_rx),
    .rst_rx_no (rst_eth_rx_n),
    .rx_o      (eth_rx),
    .clk_tx_o  (clk_eth_tx),
    .rst_tx_no (rst_eth_tx_n),
    .tx_i      (eth_tx),
    .eth_rst_no,
    .eth_rxc_i,
    .eth_rxdv_i,
    .eth_rxer_i,
    .eth_rxd_i,
    .eth_txc_i,
    .eth_txen_o,
    .eth_txer_o,
    .eth_txd_o,
    .eth_int_ni,
    .eth_led_ni
  );

  assign eth_mdio_io = eth_mdio.oe ? eth_mdio.o : 1'bz;

  ///////////
  // Sound //
  ///////////

  pano_g1_pkg::audio_t   audio;
  pano_g1_pkg::pad_out_t audio_scl, audio_sda;

  assign audio_mclk_o = audio.mclk;
  assign audio_bclk_o = audio.bclk;
  assign audio_lrc_o  = audio.lrc;
  assign audio_data_o = audio.data;
  assign audio_scl_io = audio_scl.oe ? audio_scl.o : 1'bz;
  assign audio_sda_io = audio_sda.oe ? audio_sda.o : 1'bz;

  ///////////
  // SDRAM //
  ///////////

  pano_g1_pkg::sdram_req_t sdram_req;
  logic [63:0]             sdram_rdata;
  logic [31:0]             sdram_dq;
  logic [3:0]              sdram_dqs;
  logic [31:0]             sdram_dq_t;
  logic [3:0]              sdram_dqs_t;

  sdram_phy u_sdram_phy (
    .clk_i    (clk_sys),
    .clk_100_i(clk_100),
    .req_i    (sdram_req),
    .rdata_o  (sdram_rdata),
    .ck_p_o   (sdram_ck_p_o),
    .ck_n_o   (sdram_ck_n_o),
    .cke_o    (sdram_cke_o),
    .ras_no   (sdram_ras_no),
    .cas_no   (sdram_cas_no),
    .we_no    (sdram_we_no),
    .ba_o     (sdram_ba_o),
    .a_o      (sdram_a_o),
    .dm_o     (sdram_dm_o),
    .dqs_o    (sdram_dqs),
    .dq_o     (sdram_dq),
    .dq_t_o   (sdram_dq_t),
    .dqs_t_o  (sdram_dqs_t),
    .dq_i     (sdram_dq_io)
  );

  for (genvar i = 0; i < 32; i++) begin : gen_sdram_dq
    assign sdram_dq_io[i] = sdram_dq_t[i] ? 1'bz : sdram_dq[i];
  end
  for (genvar i = 0; i < 4; i++) begin : gen_sdram_dqs
    assign sdram_dqs_io[i] = sdram_dqs_t[i] ? 1'bz : sdram_dqs[i];
  end

  /////////////
  // User IP //
  /////////////

  logic              button, uart_rx;
  pano_g1_pkg::led_t led;

  prim_flop_2sync #(
    .Width     (2),
    .ResetValue(2'b01)
  ) u_input_sync (
    .clk_i (clk_sys),
    .rst_ni(rst_sys_n),
    .d_i   ({button_i, uart_rx_i}),
    .q_o   ({button, uart_rx})
  );

  user_ip #(
    .RamBytes   (RamBytes),
    .RomInitFile(RomInitFile),
    .Machine    (Machine)
  ) u_user_ip (
    .clk_i        (clk_sys),
    .rst_ni       (rst_sys_n),
    .vga_req_i    (vga_req),
    .vga_rgb_o    (vga_rgb_user),
    .usb_ready_i  (usb_ready),
    .usb_req_o    (usb_req),
    .usb_rsp_i    (usb_rsp),
    .usb_irq_i    (usb_irq),
    .hub_scl_o    (hub_scl),
    .hub_scl_i    (hub_scl_io),
    .hub_sda_o    (hub_sda),
    .hub_sda_i    (hub_sda_io),
    .eth_ready_i  (eth_ready),
    .eth_led_ni   (eth_led_n),
    .eth_int_i    (eth_int),
    .eth_mdc_o,
    .eth_mdio_o   (eth_mdio),
    .eth_mdio_i   (eth_mdio_io),
    .clk_eth_rx_i (clk_eth_rx),
    .rst_eth_rx_ni(rst_eth_rx_n),
    .eth_rx_i     (eth_rx),
    .clk_eth_tx_i (clk_eth_tx),
    .rst_eth_tx_ni(rst_eth_tx_n),
    .eth_tx_o     (eth_tx),
    .sdram_o      (sdram_req),
    .sdram_rdata_i(sdram_rdata),
    .audio_o      (audio),
    .audio_scl_o  (audio_scl),
    .audio_scl_i  (audio_scl_io),
    .audio_sda_o  (audio_sda),
    .audio_sda_i  (audio_sda_io),
    .spi_cs_no,
    .spi_sck_o,
    .spi_mosi_o,
    .spi_miso_i,
    .button_i     (button),
    .led_o        (led),
    .uart_rx_i    (uart_rx),
    .uart_tx_o
  );

  // The LEDs light when driven low.
  assign led_red_no   = ~led.r;
  assign led_green_no = ~led.g;
  assign led_blue_no  = ~led.b;

endmodule
