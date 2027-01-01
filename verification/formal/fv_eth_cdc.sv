// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The Ethernet MAC between its three clocks, which can have any speeds and phases and can even stop. The
// synchronizers resolve late or early at will. Frames are counted, their lengths do not change while the other
// side reads them, and no buffer is ever used by both sides at once.

module fv_eth_cdc (
  input logic                   clk_i,
  input logic                   clk_rx_i,
  input logic                   clk_tx_i,
  input logic                   rst_ni,
  input pano_soc_pkg::apb_req_t apb_i,
  input pano_g1_pkg::mii_rx_t   mii_i
);

  // One reset for everything at the start, and whenever it likes later.
  logic up = 1'b0;
  logic rst_n;
  always @(posedge clk_i) up <= 1'b1;
  assign rst_n = rst_ni & up;

  pano_soc_pkg::apb_rsp_t rsp, rx_rsp, tx_rsp;
  pano_g1_pkg::mii_tx_t   mii_tx;
  pano_g1_pkg::pad_out_t  mdio;
  logic                   irq, mdc, rbusy, wbusy;
  logic [31:0]            rdata;

  apb_eth dut (
    .clk_i,
    .rst_ni     (rst_n),
    .apb_i,
    .apb_o      (rsp),
    .rxbuf_i    ('0),
    .rxbuf_o    (rx_rsp),
    .txbuf_i    ('0),
    .txbuf_o    (tx_rsp),
    .irq_o      (irq),
    .dma_re_i   (1'b0),
    .dma_raddr_i('0),
    .dma_rdata_o(rdata),
    .dma_rbusy_o(rbusy),
    .dma_we_i   (1'b0),
    .dma_waddr_i('0),
    .dma_wdata_i('0),
    .dma_wbusy_o(wbusy),
    .phy_ready_i(1'b1),
    .phy_led_ni (1'b1),
    .phy_int_i  (1'b0),
    .mdc_o      (mdc),
    .mdio_o     (mdio),
    .mdio_i     (1'b1),
    .clk_rx_i,
    .mii_rx_i   (mii_i),
    .clk_tx_i,
    .mii_tx_o   (mii_tx)
  );

  // Frames counted on both sides, modulo 4. At most two can wait.
  logic [1:0] put_q, got_q;
  logic [1:0] started_q, asked_q;

  always @(posedge clk_rx_i or negedge rst_n) begin
    if (!rst_n) put_q <= '0;
    else if (dut.done_rx) put_q <= put_q + 2'd1;
  end
  always @(posedge clk_i or negedge rst_n) begin
    if (!rst_n) begin
      got_q   <= '0;
      asked_q <= '0;
    end else begin
      if (dut.rx_free) got_q <= got_q + 2'd1;
      if (dut.tx_start) asked_q <= asked_q + 2'd1;
    end
  end
  always @(posedge clk_tx_i or negedge rst_n) begin
    if (!rst_n) started_q <= '0;
    else if (dut.start_tx) started_q <= started_q + 2'd1;
  end

  logic [1:0] waiting;
  assign waiting = put_q - got_q;

  always_comb begin
    if (rst_n) begin
      // The CPU only sees frames that are there, and takes them in the order in which they came.
      NoMore_A:  assert (waiting <= 2'd2);
      Seen_A:    assert (!dut.rx_valid || waiting != 2'd0);
      InOrder_A: assert (dut.rd_idx_q == got_q[0]);
      // The receiver never writes a buffer that the CPU owns.
      Owner_A:   assert (!(dut.ram_we && dut.full_q[dut.ram_waddr[9]]));
      Full_A:    assert ((dut.full_q & ~dut.full_rx_q) == '0);
      // The transmitter works only while the CPU knows that it is busy, and once for each request.
      Busy_A:  assert (!mii_tx.en || dut.tx_busy_q);
      Start_A: assert (!dut.start_tx || dut.tx_busy_q);
      Once_A:  assert (asked_q - started_q <= 2'd1 && (dut.tx_busy_q || asked_q == started_q));
    end
  end

  // A length stays the same from when the CPU can see it until it frees the buffer.
  logic        seen_q, tx_seen_q;
  logic [10:0] len_q, tx_len_q;
  always @(posedge clk_i or negedge rst_n) begin
    if (!rst_n) begin
      seen_q <= 1'b0;
    end else begin
      seen_q <= dut.rx_valid & ~dut.rx_free;
      len_q  <= dut.rx_len_q[dut.rd_idx_q];
      if (seen_q) Length_A: assert (dut.rx_valid && dut.rx_len_q[dut.rd_idx_q] == len_q);
      Two_C: cover (got_q == 2'd3);
    end
  end
  always @(posedge clk_tx_i or negedge rst_n) begin
    if (!rst_n) begin
      tx_seen_q <= 1'b0;
    end else begin
      tx_seen_q <= dut.start_tx | mii_tx.en;
      tx_len_q  <= dut.tx_len_q;
      if (tx_seen_q && mii_tx.en) TxLength_A: assert (dut.tx_len_q == tx_len_q);
      Second_C: cover (started_q == 2'd2);
    end
  end

endmodule
