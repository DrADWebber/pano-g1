// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Simulation wrapper for pano_soc with its SDRAM, that also shows completed CPU data writes to the
// testbench. The CPU starts in one of the RAMs, which holds the firmware under test, so the loader is not
// involved.

module pano_soc_sim #(
  parameter int unsigned RamBytes = 16 * 1024,
  parameter logic [31:0] BootAddr = pano_soc_pkg::SdramBase,
  parameter logic [7:0]  Machine  = 8'd0        // see pano_soc_pkg::machine_e
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        uart_rx_i,
  output logic        uart_tx_o,
  output logic [2:0]  gpio_o,
  input  logic        gpio_i,

  // Colours of the display, one pixel per clock while visible is 1
  output logic [23:0] vga_rgb_o,
  output logic        vga_visible_o,
  output logic        vga_vsync_no,

  // What a listener hears, a sample at a time
  output logic        sound_valid_o,
  output logic [31:0] sound_o,              // right and left

  // The pins of the USB host controller, and the control lines of its hub
  output logic        usb_rst_no,
  output logic        usb_cs_no,
  output logic        usb_rd_no,
  output logic        usb_wr_no,
  output logic [17:1] usb_addr_o,
  output logic [15:0] usb_data_o,
  input  logic [15:0] usb_data_i,
  input  logic        usb_irq_ni,
  output logic        hub_scl_o,
  output logic        hub_sda_o,
  input  logic        hub_sda_low_i,        // the hub pulls SDA low

  output logic        dbus_write_o,
  output logic [31:0] dbus_addr_o,
  output logic [31:0] dbus_wdata_o
);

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

  pano_g1_pkg::audio_t   audio;
  pano_g1_pkg::pad_out_t audio_scl, audio_sda;
  logic                  codec_low, codec_valid, codec_on, sda_line;

  assign sda_line      = ~audio_sda.oe & ~codec_low;
  assign sound_valid_o = codec_valid & codec_on;

  codec_model u_codec (
    .clk_i,
    .mclk_i  (audio.mclk),
    .bclk_i  (audio.bclk),
    .lrc_i   (audio.lrc),
    .data_i  (audio.data),
    .scl_i   (~audio_scl.oe),
    .sda_i   (sda_line),
    .sda_oe_o(codec_low),
    .valid_o (codec_valid),
    .left_o  (sound_o[15:0]),
    .right_o (sound_o[31:16]),
    .on_o    (codec_on),
    .writes_o(),
    .frame_o ()
  );

  logic                  usb_ready, usb_irq_n, usb_data_oe, hub_rst_n;
  pano_g1_pkg::usb_req_t usb_req;
  pano_g1_pkg::usb_rsp_t usb_rsp;
  pano_g1_pkg::pad_out_t hub_scl, hub_sda;

  assign hub_scl_o = ~hub_scl.oe;
  assign hub_sda_o = ~hub_sda.oe & ~hub_sda_low_i;

  usb_host_if u_usb (
    .clk_i,
    .rst_ni,
    .ready_o      (usb_ready),
    .req_i        (usb_req),
    .rsp_o        (usb_rsp),
    .irq_o        (usb_irq_n),
    .usb_rst_no,
    .usb_cs_no,
    .usb_rd_no,
    .usb_wr_no,
    .usb_addr_o,
    .usb_data_o,
    .usb_data_oe_o(usb_data_oe),
    .usb_data_i,
    .usb_irq_i    (usb_irq_ni),
    .hub_rst_no   (hub_rst_n)
  );

  logic unused_usb;
  assign unused_usb = ^{usb_data_oe, hub_rst_n};

  pano_soc #(
    .RamBytes(RamBytes),
    .BootAddr(BootAddr),
    .Machine (pano_soc_pkg::machine_e'(Machine))
  ) u_soc (
    .clk_i,
    .rst_ni,
    .uart_rx_i,
    .uart_tx_o,
    .gpio_o,
    .gpio_i,
    .spi_cs_no   (),
    .spi_sck_o   (),
    .spi_mosi_o  (),
    .spi_miso_i  (1'b1),
    .eth_ready_i (1'b1),
    .eth_led_ni  (1'b0),
    .eth_int_i   (1'b0),
    .eth_mdc_o   (),
    .eth_mdio_o  (),
    .eth_mdio_i  (1'b1),
    .clk_eth_rx_i(clk_i),
    .eth_rx_i    ('0),
    .clk_eth_tx_i(clk_i),
    .eth_tx_o    (),
    .vga_req_i    (vga_req),
    .vga_rgb_o    (vga_rgb),
    .vga_active_o (vga_active),
    .audio_o      (audio),
    .audio_scl_o  (audio_scl),
    .audio_scl_i  (~audio_scl.oe),
    .audio_sda_o  (audio_sda),
    .audio_sda_i  (sda_line),
    .usb_ready_i  (usb_ready),
    .usb_req_o    (usb_req),
    .usb_rsp_i    (usb_rsp),
    .usb_irq_ni   (usb_irq_n),
    .hub_scl_o    (hub_scl),
    .hub_scl_i    (hub_scl_o),
    .hub_sda_o    (hub_sda),
    .hub_sda_i    (hub_sda_o),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model u_sdram (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

  // An emulated machine must give 48,828 samples for each second of its own time.
  if (Machine != 8'd0) begin : gen_rate
    localparam real Hz = (Machine == 8'd1) ? 16.0e6 : (Machine == 8'd2) ? 985248.0 :
                         (Machine == 8'd3) ? 1789773.0 : (Machine == 8'd4) ? 3579545.0 : 3.5e6;
    int  samples = 0;
    real late;

    always @(posedge clk_i) begin
      if (u_soc.sound_valid) begin
        samples <= samples + 1;
        late     = real'(u_soc.gen_machine.u_machine.machine_time) / Hz -
                   real'(samples + 1) * 512.0 / 25.0e6;
        if (late > 60.0e-6 || late < -60.0e-6) begin
          $error("sample %0d comes %f us late in the machine's time", samples, late * 1.0e6);
        end
      end
    end
  end

  logic        write_q;
  logic [31:0] addr_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      write_q <= 1'b0;
      addr_q  <= '0;
    end else if (u_soc.dbus_hready) begin
      write_q <= u_soc.dbus_req.trans[1] & u_soc.dbus_req.write;
      addr_q  <= u_soc.dbus_req.addr;
    end
  end

  assign dbus_write_o = write_q & u_soc.dbus_hready;
  assign dbus_addr_o  = addr_q;
  assign dbus_wdata_o = u_soc.dbus_req.wdata;

endmodule
