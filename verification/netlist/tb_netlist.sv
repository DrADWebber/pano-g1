// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The placed and routed design from ISE on a simulated board. It starts from its real boot ROM, reads an image from
// the flash into the SDRAM, and then gets an address over the network. So this covers what no other test does: the
// netlist from Yosys, what ISE made of it, the cells of the FPGA, and the pins. It has no delays inside the chip;
// ISE's timing analysis covers those.
//
//   +flash=<file>  contents of the flash
//   +ms=<n>        stop after this time even if it is not done

`timescale 1ns / 1ps

module tb_netlist;

  // The oscillator, and the network chip's two clocks. All drift against each other.
  logic clk_100 = 1'b0, rxc = 1'b0, txc = 1'b0;
  always #5.000 clk_100 = ~clk_100;
  initial begin
    #7.3;
    forever #20.001 rxc = ~rxc;
  end
  initial begin
    #13.1;
    forever #19.999 txc = ~txc;
  end

  wire         uart_tx, spi_cs_n, spi_sck, spi_mosi, spi_miso;
  wire         ck_p, ck_n, cke, ras_n, cas_n, we_n;
  wire  [1:0]  ba;
  wire  [11:0] a;
  wire  [3:0]  dm, dqs;
  wire  [31:0] dq;
  wire         eth_mdc, eth_mdio, eth_rst_n, tx_en, tx_er;
  wire  [3:0]  txd;
  wire         hsync_n, vsync_n, usb_cs_n, usb_rd_n, usb_wr_n;
  wire         hub_scl, hub_sda, audio_scl, audio_sda;
  wire  [15:0] usb_data;
  logic        rx_dv = 1'b0;
  logic [3:0]  rxd = '0;

  pullup (eth_mdio), (hub_scl), (hub_sda), (audio_scl), (audio_sda);
  for (genvar i = 0; i < 16; i++) begin : gen_pull
    pullup (usb_data[i]);
  end

  pano_g1_top dut (
    .clk_100_i   (clk_100),
    .button_i    (1'b0),
    .led_red_no  (), .led_green_no(), .led_blue_no(),
    .uart_rx_i   (1'b1),
    .uart_tx_o   (uart_tx),
    .spi_cs_no   (spi_cs_n),
    .spi_sck_o   (spi_sck),
    .spi_mosi_o  (spi_mosi),
    .spi_miso_i  (spi_miso),
    .sdram_ck_p_o(ck_p),
    .sdram_ck_n_o(ck_n),
    .sdram_cke_o (cke),
    .sdram_ras_no(ras_n),
    .sdram_cas_no(cas_n),
    .sdram_we_no (we_n),
    .sdram_ba_o  (ba),
    .sdram_a_o   (a),
    .sdram_dm_o  (dm),
    .sdram_dqs_io(dqs),
    .sdram_dq_io (dq),
    .vga_clk_o   (), .vga_blank_no(),
    .vga_hsync_no(hsync_n),
    .vga_vsync_no(vsync_n),
    .vga_r_o     (), .vga_g_o(), .vga_b_o(),
    .usb_clk_o   (), .usb_rst_no(),
    .usb_cs_no   (usb_cs_n),
    .usb_rd_no   (usb_rd_n),
    .usb_wr_no   (usb_wr_n),
    .usb_addr_o  (),
    .usb_data_io (usb_data),
    .usb_irq_i   (1'b1),
    .hub_clk_o   (), .hub_rst_no(),
    .hub_scl_io  (hub_scl),
    .hub_sda_io  (hub_sda),
    .audio_mclk_o(), .audio_bclk_o(), .audio_lrc_o(), .audio_data_o(),
    .audio_scl_io(audio_scl),
    .audio_sda_io(audio_sda),
    .eth_refclk_o(),
    .eth_rst_no  (eth_rst_n),
    .eth_mdc_o   (eth_mdc),
    .eth_mdio_io (eth_mdio),
    .eth_int_ni  (1'b1),
    .eth_led_ni  (1'b0),
    .eth_rxc_i   (rxc),
    .eth_rxdv_i  (rx_dv),
    .eth_rxer_i  (1'b0),
    .eth_rxd_i   (rxd),
    .eth_txc_i   (txc),
    .eth_txen_o  (tx_en),
    .eth_txer_o  (tx_er),
    .eth_txd_o   (txd)
  );

  lpddr_pins #(
    .Words(64 * 1024)
  ) u_sdram (
    .ck_p_i(ck_p), .ck_n_i(ck_n), .cke_i(cke), .ras_ni(ras_n), .cas_ni(cas_n), .we_ni(we_n),
    .ba_i(ba), .a_i(a), .dm_i(dm), .dqs_io(dqs), .dq_io(dq)
  );

  spi_flash u_flash (
    .clk_i(clk_100), .cs_ni(spi_cs_n), .sck_i(spi_sck), .mosi_i(spi_mosi), .miso_o(spi_miso)
  );

  // The network chip's management pins. Its link comes up once the loader has configured it.
  wire phy_oe, phy_o, link;
  assign eth_mdio = phy_oe ? phy_o : 1'bz;
  phy_mdio u_phy (
    .mdc_i(eth_mdc), .mdio_i(eth_mdio), .mdio_oe_o(phy_oe), .mdio_o(phy_o), .cable_i(1'b1), .link_o(link)
  );

  int errors = 0;
  int limit;

  function automatic void problem(string what);
    errors++;
    $display("[tb] %0t ps: %s", $time, what);
  endfunction

  // The UART, 115200 baud
  string line = "";
  initial begin
    logic [7:0] c;
    forever begin
      @(negedge uart_tx);
      #(8680.6 * 1.5);
      for (int i = 0; i < 8; i++) begin
        c[i] = uart_tx;
        #8680.6;
      end
      if (uart_tx !== 1'b1) problem("the UART sent no stop bit");
      if (c == 8'd10) begin
        $display("[%0d us] %s", $time / 1000, line);
        line = "";
      end else begin
        line = {line, string'(c)};
      end
      $fflush;
    end
  end

  // Activity, to see how far a run got that says nothing
  int spi_clocks = 0, mdio_clocks = 0;
  always @(posedge spi_sck) spi_clocks++;
  always @(posedge eth_mdc) mdio_clocks++;

  // Frames from the G1
  logic [7:0]  sent [2048];
  int          nibbles = 0;
  int          kind;                       // of the DHCP message: 1 discover, 3 request
  event        got_frame;

  function automatic logic [31:0] crc(logic [31:0] c, logic [7:0] data);
    c = c ^ 32'(data);
    for (int i = 0; i < 8; i++) c = (c >> 1) ^ (c[0] ? 32'hEDB88320 : 32'd0);
    return c;
  endfunction

  // The chip samples at the rising edge. The design changes the pins after it.
  always @(posedge txc) begin
    logic [31:0] c;
    if (tx_en === 1'b1) begin
      if (nibbles[0]) sent[nibbles/2][7:4] = txd;
      else sent[nibbles/2][3:0] = txd;
      nibbles = nibbles + 1;
    end else if (nibbles != 0) begin
      c = '1;
      for (int i = 8; i < nibbles / 2; i++) c = crc(c, sent[i]);
      $display("[%0d us] frame of %0d bytes from %h", $time / 1000, nibbles / 2 - 8,
               {sent[14], sent[15], sent[16], sent[17], sent[18], sent[19]});
      if (c != 32'hDEBB20E3 || nibbles % 2 != 0) problem("the frame's check sequence is wrong");
      if (sent[7] != 8'hD5 || sent[0] != 8'h55) problem("the preamble is wrong");
      nibbles = 0;
      kind = (sent[8+12] == 8'h08 && sent[8+13] == 8'h00 && sent[8+37] == 8'd67) ? 32'(sent[8+42+242]) : 0;
      -> got_frame;
    end
  end

  // A DHCP server that gives out 10.0.0.2
  logic [7:0] answer [512];

  task automatic reply(input logic [7:0] message);
    logic [31:0] c, sum;
    int          size;
    size = 42 + 256;
    for (int i = 0; i < 512; i++) answer[i] = 8'd0;
    for (int i = 0; i < 6; i++) answer[i] = 8'hFF;
    answer[6] = 8'h02; answer[11] = 8'h01; answer[12] = 8'h08;
    // IP from 10.0.0.1 to everybody, UDP from port 67 to 68, without a UDP check sum
    answer[14] = 8'h45; answer[17] = 8'(size - 14); answer[16] = 8'((size - 14) >> 8);
    answer[22] = 8'd64; answer[23] = 8'd17; answer[26] = 8'd10; answer[29] = 8'd1;
    for (int i = 30; i < 34; i++) answer[i] = 8'hFF;
    sum = 0;
    for (int i = 14; i < 34; i += 2) sum = sum + {16'd0, answer[i], answer[i+1]};
    sum = {16'd0, sum[15:0]} + {16'd0, sum[31:16]};
    {answer[24], answer[25]} = ~(sum[15:0] + 16'(sum[31:16]));
    answer[35] = 8'd67; answer[37] = 8'd68; answer[39] = 8'(size - 34); answer[38] = 8'((size - 34) >> 8);
    answer[42] = 8'd2; answer[43] = 8'd1; answer[44] = 8'd6;
    for (int i = 4; i < 8; i++) answer[42+i] = sent[8+42+i];
    answer[42+16] = 8'd10; answer[42+19] = 8'd2;
    for (int i = 28; i < 34; i++) answer[42+i] = sent[8+42+i];
    {answer[42+236], answer[42+237], answer[42+238], answer[42+239]} = 32'h63825363;
    {answer[42+240], answer[42+241], answer[42+242]} = {8'd53, 8'd1, message};
    {answer[42+243], answer[42+244], answer[42+245], answer[42+248]} = {8'd54, 8'd4, 8'd10, 8'd1};
    {answer[42+249], answer[42+250], answer[42+253]} = {8'd51, 8'd4, 8'h0E};
    answer[42+255] = 8'hFF;
    c = '1;
    for (int i = 0; i < size; i++) c = crc(c, answer[i]);
    for (int i = 0; i < 4; i++) answer[size+i] = 8'(~c >> (8 * i));
    #50_000;
    // The chip changes the data at the falling edge.
    for (int i = -8; i < size + 4; i++) begin
      for (int half = 0; half < 2; half++) begin
        @(negedge rxc);
        #1 rx_dv = 1'b1;
        rxd = (i < 0) ? ((i == -1 && half == 1) ? 4'hD : 4'h5) : 4'(answer[i] >> (4 * half));
      end
    end
    @(negedge rxc);
    #1 rx_dv = 1'b0;
  endtask

  // Discover, offer, request, acknowledge
  initial begin
    for (int want = 1; want <= 3; want += 2) begin
      do @got_frame; while (kind != want);
      $display("[tb] DHCP %0s: xid %h", (want == 1) ? "discover" : "request",
               {sent[8+46], sent[8+47], sent[8+48], sent[8+49]});
      reply(want == 1 ? 8'd2 : 8'd5);
    end
    // With an address, it announces itself or answers. An ARP request must bring an ARP reply.
    #200_000;
    ask();
    do @got_frame; while (!(sent[8+12] == 8'h08 && sent[8+13] == 8'h06 && sent[8+21] == 8'd2));
    if ({sent[8+28], sent[8+29], sent[8+30], sent[8+31]} != 32'h0A000002) problem("wrong address in the ARP reply");
    #1000;
    if (u_sdram.errors != 0) problem("the SDRAM model saw errors");
    $display("RESULT %0d errors, %0d SDRAM reads, %0d writes", errors, u_sdram.reads, u_sdram.writes);
    $finish;
  end

  task automatic ask();
    logic [31:0] c;
    for (int i = 0; i < 60; i++) answer[i] = 8'd0;
    for (int i = 0; i < 6; i++) answer[i] = 8'hFF;
    answer[6] = 8'h02; answer[11] = 8'h01; answer[12] = 8'h08; answer[13] = 8'h06;
    answer[15] = 8'd1; answer[16] = 8'h08; answer[18] = 8'd6; answer[19] = 8'd4; answer[21] = 8'd1;
    answer[22] = 8'h02; answer[27] = 8'h01; answer[28] = 8'd10; answer[31] = 8'd1;
    answer[38] = 8'd10; answer[41] = 8'd2;
    c = '1;
    for (int i = 0; i < 60; i++) c = crc(c, answer[i]);
    for (int i = 0; i < 4; i++) answer[60+i] = 8'(~c >> (8 * i));
    for (int i = -8; i < 64; i++) begin
      for (int half = 0; half < 2; half++) begin
        @(negedge rxc);
        #1 rx_dv = 1'b1;
        rxd = (i < 0) ? ((i == -1 && half == 1) ? 4'hD : 4'h5) : 4'(answer[i] >> (4 * half));
      end
    end
    @(negedge rxc);
    #1 rx_dv = 1'b0;
  endtask

  initial begin
    if (!$value$plusargs("ms=%d", limit)) limit = 400;
    for (int i = 0; i < limit; i++) begin
      #1_000_000;
      if (i < 20 || i % 20 == 19) begin
        $display("[%0d ms] %0d SPI clocks, %0d MDIO clocks, SDRAM %0d reads %0d writes, link %b",
                 i + 1, spi_clocks, mdio_clocks, u_sdram.reads, u_sdram.writes, link);
      end
      $fflush;
    end
    problem("not finished in time");
    $display("RESULT %0d errors", errors);
    $finish;
  end

endmodule
