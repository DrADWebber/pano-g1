// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of eth_mii_if: data passes through in both clock domains, and the PHY reset is
// long enough.

module tb_eth_mii_if;

  timeunit 1ns;
  timeprecision 1ps;

  logic                 clk = 1'b0;
  logic                 rst_n = 1'b0;
  logic                 rxc = 1'b0;
  logic                 txc = 1'b0;
  logic                 ready, led_n, intr, clk_rx, rst_rx_n, clk_tx, rst_tx_n, phy_rst_n;
  logic                 rxdv = 1'b0;
  logic                 rxer = 1'b0;
  logic [3:0]           rxd = '0;
  logic                 txen, txer;
  logic [3:0]           txd;
  pano_g1_pkg::mii_rx_t rx;
  pano_g1_pkg::mii_tx_t tx = '0;

  int unsigned errors = 0;

  always #20ns clk = ~clk;
  always #20.3ns rxc = ~rxc;
  always #19.7ns txc = ~txc;

  eth_mii_if u_dut (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .ready_o   (ready),
    .led_no    (led_n),
    .int_o     (intr),
    .clk_rx_o  (clk_rx),
    .rst_rx_no (rst_rx_n),
    .rx_o      (rx),
    .clk_tx_o  (clk_tx),
    .rst_tx_no (rst_tx_n),
    .tx_i      (tx),
    .eth_rst_no(phy_rst_n),
    .eth_rxc_i (rxc),
    .eth_rxdv_i(rxdv),
    .eth_rxer_i(rxer),
    .eth_rxd_i (rxd),
    .eth_txc_i (txc),
    .eth_txen_o(txen),
    .eth_txer_o(txer),
    .eth_txd_o (txd),
    .eth_int_ni(1'b0),
    .eth_led_ni(1'b1)
  );

  function automatic void check(logic ok, string what);
    if (!ok) begin
      errors++;
      $display("FAIL %0t: %s", $time, what);
    end
  endfunction

  initial begin
    realtime    t0;
    logic [5:0] v;

    #100ns rst_n = 1'b1;
    t0 = $realtime;
    @(posedge phy_rst_n) check($realtime - t0 >= 50_000, "PHY reset shorter than 50 us");
    check(!ready, "ready too early");
    @(posedge ready) check(led_n && intr, "status inputs");
    check(rst_rx_n && rst_tx_n, "clock domain resets not released");

    // The PHY changes its outputs on the falling edge of the receive clock.
    repeat (100) begin
      v = 6'($urandom);
      @(negedge rxc) {rxdv, rxer, rxd} = v;
      @(posedge rxc);
      #1ns check({rx.dv, rx.er, rx.d} == v, "receive data");
    end
    repeat (100) begin
      v = 6'($urandom);
      @(posedge clk_tx);
      #1ns tx = '{en: v[4], d: v[3:0]};
      @(posedge clk_tx);
      #1ns check({txen, txd} == v[4:0] && !txer, "transmit data");
    end

    if (errors != 0) $fatal(1, "tb_eth_mii_if: %0d errors", errors);
    $display("PASS tb_eth_mii_if");
    $finish;
  end

  // Watchdog
  initial begin
    #10ms;
    $fatal(1, "tb_eth_mii_if: timed out after %0d errors", errors);
  end

endmodule
