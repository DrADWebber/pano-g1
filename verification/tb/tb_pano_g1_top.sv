// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking smoke test of the whole board: clocks, resets, VGA timing and picture, and idle
// levels on the other pins. The CPU has no firmware here; the cocotb and C++ tests cover it.

module tb_pano_g1_top;

  timeunit 1ns;
  timeprecision 1ps;

  logic        clk_100 = 1'b0;
  logic        led_red_n, led_green_n, led_blue_n, uart_tx, spi_cs_n;
  logic        vga_clk, blank_n, hsync_n, vsync_n;
  logic [7:0]  r, g, b;
  logic        usb_clk, usb_rst_n, usb_cs_n, usb_rd_n, usb_wr_n;
  logic [17:1] usb_addr;
  wire  [15:0] usb_data;
  wire  [3:0]  sdram_dqs;
  wire  [31:0] sdram_dq;
  logic        hub_clk, hub_rst_n;
  wire         hub_scl, hub_sda, audio_scl, audio_sda, eth_mdio;
  logic        eth_refclk, eth_rst_n, eth_mdc, eth_txen, eth_txer;
  logic        eth_rxc = 1'b0;
  logic        eth_txc = 1'b0;
  logic [3:0]  eth_txd;

  int unsigned errors = 0;

  always #5ns clk_100 = ~clk_100;
  always #20.1ns eth_rxc = ~eth_rxc;
  always #19.9ns eth_txc = ~eth_txc;

  pano_g1_top #(
    .RstHoldCycles(100),
    .RstWaitCycles(100)
  ) u_dut (
    .clk_100_i   (clk_100),
    .button_i    (1'b0),
    .led_red_no  (led_red_n),
    .led_green_no(led_green_n),
    .led_blue_no (led_blue_n),
    .uart_rx_i   (1'b1),
    .uart_tx_o   (uart_tx),
    .spi_cs_no   (spi_cs_n),
    .spi_sck_o   (),
    .spi_mosi_o  (),
    .spi_miso_i  (1'b1),
    .sdram_ck_p_o(),
    .sdram_ck_n_o(),
    .sdram_cke_o (),
    .sdram_ras_no(),
    .sdram_cas_no(),
    .sdram_we_no (),
    .sdram_ba_o  (),
    .sdram_a_o   (),
    .sdram_dm_o  (),
    .sdram_dqs_io(sdram_dqs),
    .sdram_dq_io (sdram_dq),
    .vga_clk_o   (vga_clk),
    .vga_blank_no(blank_n),
    .vga_hsync_no(hsync_n),
    .vga_vsync_no(vsync_n),
    .vga_r_o     (r),
    .vga_g_o     (g),
    .vga_b_o     (b),
    .usb_clk_o   (usb_clk),
    .usb_rst_no  (usb_rst_n),
    .usb_cs_no   (usb_cs_n),
    .usb_rd_no   (usb_rd_n),
    .usb_wr_no   (usb_wr_n),
    .usb_addr_o  (usb_addr),
    .usb_data_io (usb_data),
    .usb_irq_i   (1'b1),
    .hub_clk_o   (hub_clk),
    .hub_rst_no  (hub_rst_n),
    .hub_scl_io  (hub_scl),
    .hub_sda_io  (hub_sda),
    .audio_mclk_o(),
    .audio_bclk_o(),
    .audio_lrc_o (),
    .audio_data_o(),
    .audio_scl_io(audio_scl),
    .audio_sda_io(audio_sda),
    .eth_refclk_o(eth_refclk),
    .eth_rst_no  (eth_rst_n),
    .eth_mdc_o   (eth_mdc),
    .eth_mdio_io (eth_mdio),
    .eth_int_ni  (1'b1),
    .eth_led_ni  (1'b1),
    .eth_rxc_i   (eth_rxc),
    .eth_rxdv_i  (1'b0),
    .eth_rxer_i  (1'b0),
    .eth_rxd_i   (4'h0),
    .eth_txc_i   (eth_txc),
    .eth_txen_o  (eth_txen),
    .eth_txer_o  (eth_txer),
    .eth_txd_o   (eth_txd)
  );

  function automatic void check(logic ok, string what);
    if (!ok) begin
      errors++;
      if (errors < 20) $display("FAIL %0t: %s", $time, what);
    end
  endfunction

  // Watch the DAC pins as the DAC does, on the rising pixel clock, starting from a vertical sync.
  int unsigned hs_low, line_len, visible, lines, visible_lines, vs_low_lines;

  task automatic check_frame();
    logic [7:0] want;
    logic       vs_prev;

    // Start at the falling edge of the horizontal sync that follows the vertical sync edge.
    do begin
      vs_prev = vsync_n;
      @(posedge vga_clk);
    end while (!(vs_prev && !vsync_n));
    @(negedge hsync_n);
    lines         = 0;
    visible_lines = 0;
    vs_low_lines  = 0;
    do begin
      hs_low   = 0;
      line_len = 0;
      visible  = 0;
      vs_prev  = vsync_n;
      do begin
        @(posedge vga_clk);
        line_len++;
        if (!hsync_n) hs_low++;
        if (blank_n) begin
          want = (visible < 512) ? 8'(visible / 2) : 8'd0;
          unique case (visible_lines / 128)
            0:       check({r, g, b} == {want, 16'd0}, "red ramp");
            1:       check({r, g, b} == {8'd0, want, 8'd0}, "green ramp");
            2:       check({r, g, b} == {16'd0, want}, "blue ramp");
            default: check({r, g, b} == {3{want}}, "grey ramp");
          endcase
          visible++;
        end else begin
          check({r, g, b} == '0, "colour outside the picture");
        end
      end while (line_len < 800);
      check(hs_low == 96, "horizontal sync width");
      // The next sync pulse must start exactly 800 pixels after this one did.
      check(hsync_n, "line too short");
      #21ns check(!hsync_n, "line too long");
      check(visible == 0 || visible == 640, "visible pixels per line");
      if (visible != 0) visible_lines++;
      if (!vs_prev) vs_low_lines++;
      lines++;
    end while (lines < 525);
    check(visible_lines == 480, "visible lines per frame");
    check(vs_low_lines == 2 || vs_low_lines == 1, "vertical sync width");
  endtask

  initial begin
    realtime     t0;
    int unsigned toggles;

    check(!usb_rst_n && !hub_rst_n && !eth_rst_n, "chips must start in reset");
    wait (usb_rst_n && hub_rst_n && eth_rst_n);

    @(posedge eth_refclk) t0 = $realtime;
    @(posedge eth_refclk) check($realtime - t0 == 40, "Ethernet reference is not 25 MHz");

    toggles = 0;
    for (int unsigned i = 0; i < 100; i++) begin
      @(posedge hub_clk);
      #1ns if (usb_clk) toggles++;
    end
    check(toggles == 50, "USB clock is not half of the hub clock");

    check(led_red_n && led_green_n && led_blue_n, "LEDs should be off");
    check(uart_tx, "UART should be idle");
    check(spi_cs_n, "flash should not be selected");

    check_frame();

    check(usb_cs_n && usb_rd_n && usb_wr_n, "USB bus should be idle");
    check(!eth_txen && !eth_txer, "Ethernet should not transmit");

    if (errors != 0) $fatal(1, "tb_pano_g1_top: %0d errors", errors);
    $display("PASS tb_pano_g1_top (one full frame)");
    $finish;
  end

  // Watchdog
  initial begin
    #60ms;
    $fatal(1, "tb_pano_g1_top: timed out after %0d errors", errors);
  end

endmodule
