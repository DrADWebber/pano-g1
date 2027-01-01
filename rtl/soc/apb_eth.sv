// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// 10/100 Ethernet MAC for an MII PHY, full duplex, with two receive buffers and one transmit
// buffer.
//
// Registers (apb_i):
//   0x00 CTRL    bit 0 receive enable, bit 1 accept every address, bit 2 receive interrupt enable,
//                bit 3 transmit interrupt enable
//   0x04 STATUS  bit 0 level of the PHY's LED 0 pin, bit 1 PHY out of reset, bit 2 frame received,
//                bit 3 transmitter busy, bit 4 which buffer holds the received frame, bit 5 PHY interrupt pin
//   0x08 RXLEN   length of the received frame, without its check sequence
//   0x0C RXFREE  write anything to free the buffer
//   0x10 TXLEN   write a length to send the transmit buffer; ignored while busy
//   0x14 MACLO   last four bytes of our address, first of them in bits 31:24
//   0x18 MACHI   first two bytes of our address, first of them in bits 15:8
//   0x1C MDIO    bit 0 MDC, bit 1 data out, bit 2 output enable, bit 3 data in
//   0x20 RXBAD   damaged frames, 16 bits, wraps
//   0x24 RXDROP  good frames lost because both buffers were full, 16 bits, wraps
//
// Change the address or the accept bit only while receiving is disabled, and allow a frame time for
// a frame in progress to end.
//
// Buffers: rxbuf_i reads the two receive buffers at 0x000 and 0x800. txbuf_i writes the transmit
// buffer at 0x000, in whole words only. Frames start at byte 2 of a buffer, so that the IP header
// is on a word boundary. Bytes are in little-endian order, as the CPU sees memory.
//
// The LED pin is low while the link is up, but it blinks with traffic. Software should read the
// link state from the PHY over MDIO.
//
// There is no collision handling, so a half-duplex hub will lose some frames.

module apb_eth (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  input  pano_soc_pkg::apb_req_t rxbuf_i,
  output pano_soc_pkg::apb_rsp_t rxbuf_o,
  input  pano_soc_pkg::apb_req_t txbuf_i,
  output pano_soc_pkg::apb_rsp_t txbuf_o,
  output logic                   irq_o,

  // The copy engine's access to the buffers. It waits while the CPU uses them.
  input  logic                   dma_re_i,
  input  logic [11:2]            dma_raddr_i,
  output logic [31:0]            dma_rdata_o,
  output logic                   dma_rbusy_o,
  input  logic                   dma_we_i,
  input  logic [10:2]            dma_waddr_i,
  input  logic [31:0]            dma_wdata_i,
  output logic                   dma_wbusy_o,

  // PHY status and management, already synchronous to clk_i
  input  logic                   phy_ready_i,
  input  logic                   phy_led_ni,
  input  logic                   phy_int_i,
  output logic                   mdc_o,
  output pano_g1_pkg::pad_out_t  mdio_o,
  input  logic                   mdio_i,

  input  logic                   clk_rx_i,
  input  pano_g1_pkg::mii_rx_t   mii_rx_i,
  input  logic                   clk_tx_i,
  output pano_g1_pkg::mii_tx_t   mii_tx_o
);

  localparam int unsigned BufWords = 512;

  localparam logic [9:0] RegCtrl   = 10'd0;
  localparam logic [9:0] RegStatus = 10'd1;
  localparam logic [9:0] RegRxLen  = 10'd2;
  localparam logic [9:0] RegRxFree = 10'd3;
  localparam logic [9:0] RegTxLen  = 10'd4;
  localparam logic [9:0] RegMacLo  = 10'd5;
  localparam logic [9:0] RegMacHi  = 10'd6;
  localparam logic [9:0] RegMdio   = 10'd7;
  localparam logic [9:0] RegRxBad  = 10'd8;
  localparam logic [9:0] RegRxDrop = 10'd9;

  // Both PHY clock domains reset together with this block, including on a watchdog reset.
  logic rst_rx_n, rst_tx_n;

  prim_rst_sync u_rst_sync_rx (
    .clk_i (clk_rx_i),
    .rst_ni,
    .rst_no(rst_rx_n)
  );

  prim_rst_sync u_rst_sync_tx (
    .clk_i (clk_tx_i),
    .rst_ni,
    .rst_no(rst_tx_n)
  );

  ///////////////
  // Registers //
  ///////////////

  logic        wr;
  logic [9:0]  addr;
  logic [3:0]  ctrl_q;
  logic [47:0] mac_q;
  logic [2:0]  mdio_q;
  logic        mdio_in;
  logic [15:0] bad_cnt_q, drop_cnt_q;
  logic        rx_valid, rx_free, rx_bad, rx_drop, rd_idx_q;
  logic [1:0]  full_q;
  logic [10:0] tx_len_q;
  logic        tx_start, tx_done, tx_busy_q;

  assign addr     = apb_i.paddr[11:2];
  assign wr       = apb_i.psel & apb_i.penable & apb_i.pwrite;
  assign rx_valid = full_q[rd_idx_q];
  assign rx_free  = wr & (addr == RegRxFree) & rx_valid;
  assign tx_start = wr & (addr == RegTxLen) & ~tx_busy_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ctrl_q     <= '0;
      mac_q      <= '0;
      mdio_q     <= '0;
      bad_cnt_q  <= '0;
      drop_cnt_q <= '0;
      tx_len_q   <= '0;
      tx_busy_q  <= 1'b0;
    end else begin
      if (wr) begin
        unique case (addr)
          RegCtrl:  ctrl_q       <= apb_i.pwdata[3:0];
          RegMacLo: mac_q[31:0]  <= apb_i.pwdata;
          RegMacHi: mac_q[47:32] <= apb_i.pwdata[15:0];
          RegMdio:  mdio_q       <= apb_i.pwdata[2:0];
          default: ;
        endcase
      end
      if (tx_start) begin
        tx_len_q  <= apb_i.pwdata[10:0];
        tx_busy_q <= 1'b1;
      end else if (tx_done) begin
        tx_busy_q <= 1'b0;
      end
      bad_cnt_q  <= bad_cnt_q + 16'(rx_bad);
      drop_cnt_q <= drop_cnt_q + 16'(rx_drop);
    end
  end

  prim_flop_2sync #(
    .Width(1)
  ) u_mdio_sync (
    .clk_i,
    .rst_ni,
    .d_i(mdio_i),
    .q_o(mdio_in)
  );

  assign mdc_o  = mdio_q[0];
  assign mdio_o = '{o: mdio_q[1], oe: mdio_q[2]};
  assign irq_o  = (ctrl_q[2] & rx_valid) | (ctrl_q[3] & ~tx_busy_q);

  logic [1:0][10:0] rx_len_q;

  always_comb begin
    unique case (addr)
      RegCtrl:   apb_o.prdata = 32'(ctrl_q);
      RegStatus: apb_o.prdata = 32'({phy_int_i, rd_idx_q, tx_busy_q, rx_valid, phy_ready_i,
                                     phy_led_ni});
      RegRxLen:  apb_o.prdata = 32'(rx_len_q[rd_idx_q]);
      RegTxLen:  apb_o.prdata = 32'(tx_len_q);
      RegMacLo:  apb_o.prdata = mac_q[31:0];
      RegMacHi:  apb_o.prdata = 32'(mac_q[47:32]);
      RegMdio:   apb_o.prdata = 32'({mdio_in, mdio_q});
      RegRxBad:  apb_o.prdata = 32'(bad_cnt_q);
      RegRxDrop: apb_o.prdata = 32'(drop_cnt_q);
      default:   apb_o.prdata = '0;
    endcase
  end

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;

  /////////////
  // Receive //
  /////////////

  // The receiver marks a buffer as full in its own domain when it finishes a frame, and unmarks it
  // when the CPU's release arrives. The CPU side keeps a copy in the same way. Each side learns of
  // the other's change a few clocks late, which is always the safe direction.
  logic        rx_enable_rx, promiscuous_rx;
  logic        done_rx, done_idx_rx, bad_rx, drop_rx;
  logic [10:0] done_len_rx;
  logic [1:0]  full_rx_q, free_rx, done_sys, free_sys;
  logic        ram_we;
  logic [9:0]  ram_waddr;
  logic [31:0] ram_wdata;

  // These bits lead to several registers, which must agree. The MAC address only leads to one, so it needs no
  // synchronizer: if it changes during a frame, that frame may be taken or not.
  prim_flop_2sync #(
    .Width(2)
  ) u_ctrl_sync (
    .clk_i (clk_rx_i),
    .rst_ni(rst_rx_n),
    .d_i   (ctrl_q[1:0]),
    .q_o   ({promiscuous_rx, rx_enable_rx})
  );

  eth_rx #(
    .BufWords(BufWords)
  ) u_eth_rx (
    .clk_i        (clk_rx_i),
    .rst_ni       (rst_rx_n),
    .mii_i        (mii_rx_i),
    .enable_i     (rx_enable_rx),
    .promiscuous_i(promiscuous_rx),
    .mac_i        (mac_q),
    .full_i       (full_rx_q),
    .done_o       (done_rx),
    .done_idx_o   (done_idx_rx),
    .done_len_o   (done_len_rx),
    .bad_o        (bad_rx),
    .drop_o       (drop_rx),
    .ram_we_o     (ram_we),
    .ram_addr_o   (ram_waddr),
    .ram_wdata_o  (ram_wdata)
  );

  for (genvar i = 0; i < 2; i++) begin : gen_rx_buf
    logic done;
    assign done        = done_rx & (done_idx_rx == 1'(i));
    assign free_sys[i] = rx_free & (rd_idx_q == 1'(i));

    prim_pulse_sync u_done_sync (
      .clk_src_i (clk_rx_i),
      .rst_src_ni(rst_rx_n),
      .pulse_i   (done),
      .clk_dst_i (clk_i),
      .rst_dst_ni(rst_ni),
      .pulse_o   (done_sys[i])
    );

    prim_pulse_sync u_free_sync (
      .clk_src_i (clk_i),
      .rst_src_ni(rst_ni),
      .pulse_i   (free_sys[i]),
      .clk_dst_i (clk_rx_i),
      .rst_dst_ni(rst_rx_n),
      .pulse_o   (free_rx[i])
    );

    always_ff @(posedge clk_rx_i or negedge rst_rx_n) begin
      if (!rst_rx_n) begin
        full_rx_q[i] <= 1'b0;
        rx_len_q[i]  <= '0;
      end else if (done) begin
        full_rx_q[i] <= 1'b1;
        rx_len_q[i]  <= done_len_rx;  // stable while the CPU side reads it
      end else if (free_rx[i]) begin
        full_rx_q[i] <= 1'b0;
      end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        full_q[i] <= 1'b0;
      end else if (done_sys[i]) begin
        full_q[i] <= 1'b1;
      end else if (free_sys[i]) begin
        full_q[i] <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_idx_q <= 1'b0;
    end else if (rx_free) begin
      rd_idx_q <= ~rd_idx_q;
    end
  end

  prim_pulse_sync u_bad_sync (
    .clk_src_i (clk_rx_i),
    .rst_src_ni(rst_rx_n),
    .pulse_i   (bad_rx),
    .clk_dst_i (clk_i),
    .rst_dst_ni(rst_ni),
    .pulse_o   (rx_bad)
  );

  prim_pulse_sync u_drop_sync (
    .clk_src_i (clk_rx_i),
    .rst_src_ni(rst_rx_n),
    .pulse_i   (drop_rx),
    .clk_dst_i (clk_i),
    .rst_dst_ni(rst_ni),
    .pulse_o   (rx_drop)
  );

  // The RAM needs a clock to answer. It reads during the APB setup phase.
  prim_ram_1r1w_2clk #(
    .Depth(2 * BufWords)
  ) u_rx_ram (
    .clk_w_i (clk_rx_i),
    .w_en_i  (ram_we),
    .w_addr_i(ram_waddr),
    .w_data_i(ram_wdata),
    .clk_r_i (clk_i),
    .r_en_i  (dma_rbusy_o | dma_re_i),
    .r_addr_i(dma_rbusy_o ? rxbuf_i.paddr[11:2] : dma_raddr_i),
    .r_data_o(rxbuf_o.prdata)
  );

  assign dma_rbusy_o     = rxbuf_i.psel & ~rxbuf_i.penable;
  assign dma_rdata_o     = rxbuf_o.prdata;
  assign rxbuf_o.pready  = 1'b1;
  assign rxbuf_o.pslverr = rxbuf_i.psel & rxbuf_i.penable & rxbuf_i.pwrite;

  //////////////
  // Transmit //
  //////////////

  logic       start_tx, done_tx, tx_we;
  logic [8:0] tx_raddr;
  logic [31:0] tx_rdata;

  prim_pulse_sync u_tx_start_sync (
    .clk_src_i (clk_i),
    .rst_src_ni(rst_ni),
    .pulse_i   (tx_start),
    .clk_dst_i (clk_tx_i),
    .rst_dst_ni(rst_tx_n),
    .pulse_o   (start_tx)
  );

  prim_pulse_sync u_tx_done_sync (
    .clk_src_i (clk_tx_i),
    .rst_src_ni(rst_tx_n),
    .pulse_i   (done_tx),
    .clk_dst_i (clk_i),
    .rst_dst_ni(rst_ni),
    .pulse_o   (tx_done)
  );

  assign tx_we = txbuf_i.psel & txbuf_i.penable & txbuf_i.pwrite & ~txbuf_i.paddr[11] &
                 (txbuf_i.pstrb == '1);

  prim_ram_1r1w_2clk #(
    .Depth(BufWords)
  ) u_tx_ram (
    .clk_w_i (clk_i),
    .w_en_i  (tx_we | dma_we_i),
    .w_addr_i(tx_we ? txbuf_i.paddr[10:2] : dma_waddr_i),
    .w_data_i(tx_we ? txbuf_i.pwdata : dma_wdata_i),
    .clk_r_i (clk_tx_i),
    .r_en_i  (1'b1),
    .r_addr_i(tx_raddr),
    .r_data_o(tx_rdata)
  );

  eth_tx #(
    .BufWords(BufWords)
  ) u_eth_tx (
    .clk_i      (clk_tx_i),
    .rst_ni     (rst_tx_n),
    .mii_o      (mii_tx_o),
    .start_i    (start_tx),
    .len_i      (tx_len_q),
    .done_o     (done_tx),
    .ram_addr_o (tx_raddr),
    .ram_rdata_i(tx_rdata)
  );

  assign dma_wbusy_o     = tx_we;
  assign txbuf_o.pready  = 1'b1;
  assign txbuf_o.pslverr = txbuf_i.psel & txbuf_i.penable & ~tx_we;
  assign txbuf_o.prdata  = '0;

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pstrb, rxbuf_i.paddr[31:12],
                        rxbuf_i.paddr[1:0], rxbuf_i.pstrb, rxbuf_i.pwdata, txbuf_i.paddr[31:12],
                        txbuf_i.paddr[1:0]};

endmodule
