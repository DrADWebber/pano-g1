// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// 16550-compatible UART with 16-byte FIFOs.
//
// Registers are 32 bits apart and use only the low byte. The divisor has a 6-bit fraction (DLF) at
// offset 0xC0, as on the DesignWare UART: baud = clock / (16 * (divisor + DLF / 64)).
//
//   0x00 RBR/THR, or DLL with DLAB set   0x0C LCR   0x18 MSR
//   0x04 IER, or DLM with DLAB set       0x10 MCR   0x1C SCR
//   0x08 IIR (read) / FCR (write)        0x14 LSR   0xC0 DLF
//
// There are no modem control pins. MSR reads as if the other end is always ready.

module apb_uart (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  // rx_i must already be synchronous to clk_i.
  input  logic                   rx_i,
  output logic                   tx_o
);

  localparam int unsigned FifoDepth  = 16;
  localparam int unsigned CountWidth = $clog2(FifoDepth) + 1;

  // Register numbers, from address bits 7:2
  localparam logic [5:0] RegData = 6'h00;
  localparam logic [5:0] RegIer  = 6'h01;
  localparam logic [5:0] RegIir  = 6'h02;
  localparam logic [5:0] RegLcr  = 6'h03;
  localparam logic [5:0] RegMcr  = 6'h04;
  localparam logic [5:0] RegLsr  = 6'h05;
  localparam logic [5:0] RegMsr  = 6'h06;
  localparam logic [5:0] RegScr  = 6'h07;
  localparam logic [5:0] RegDlf  = 6'h30;

  typedef struct packed {
    logic       break_seen;
    logic       frame_err;
    logic       parity_err;
    logic [7:0] data;
  } rx_entry_t;

  /////////////////////
  // Register access //
  /////////////////////

  logic       access, wr, rd, dlab;
  logic [5:0] addr;
  logic [7:0] wdata, rdata;

  assign access = apb_i.psel & apb_i.penable & (apb_i.paddr[11:8] == '0);
  assign wr     = access & apb_i.pwrite & apb_i.pstrb[0];
  assign rd     = access & ~apb_i.pwrite;
  assign addr   = apb_i.paddr[7:2];
  assign wdata  = apb_i.pwdata[7:0];

  logic [3:0]  ier_q, ier_d;
  logic [7:0]  lcr_q, lcr_d;
  logic [4:0]  mcr_q, mcr_d;
  logic [7:0]  scr_q, scr_d;
  logic [15:0] div_q, div_d;
  logic [5:0]  dlf_q, dlf_d;
  logic        fifo_en_q, fifo_en_d;
  logic [1:0]  trigger_q, trigger_d;
  logic        rx_clear, tx_clear, div_write;

  assign dlab = lcr_q[7];

  always_comb begin
    ier_d     = ier_q;
    lcr_d     = lcr_q;
    mcr_d     = mcr_q;
    scr_d     = scr_q;
    div_d     = div_q;
    dlf_d     = dlf_q;
    fifo_en_d = fifo_en_q;
    trigger_d = trigger_q;
    rx_clear  = 1'b0;
    tx_clear  = 1'b0;
    div_write = 1'b0;
    if (wr) begin
      unique case (addr)
        RegData: begin
          if (dlab) begin
            div_d[7:0] = wdata;
            div_write  = 1'b1;
          end
        end
        RegIer: begin
          if (dlab) begin
            div_d[15:8] = wdata;
            div_write   = 1'b1;
          end else begin
            ier_d = wdata[3:0];
          end
        end
        RegIir: begin  // FCR
          fifo_en_d = wdata[0];
          trigger_d = wdata[7:6];
          // Turning the FIFOs on or off also empties them.
          rx_clear  = wdata[1] | (wdata[0] != fifo_en_q);
          tx_clear  = wdata[2] | (wdata[0] != fifo_en_q);
        end
        RegLcr:  lcr_d = wdata;
        RegMcr:  mcr_d = wdata[4:0];
        RegScr:  scr_d = wdata;
        RegDlf: begin
          dlf_d     = wdata[5:0];
          div_write = 1'b1;
        end
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ier_q     <= '0;
      lcr_q     <= '0;
      mcr_q     <= '0;
      scr_q     <= '0;
      div_q     <= '0;
      dlf_q     <= '0;
      fifo_en_q <= 1'b0;
      trigger_q <= '0;
    end else begin
      ier_q     <= ier_d;
      lcr_q     <= lcr_d;
      mcr_q     <= mcr_d;
      scr_q     <= scr_d;
      div_q     <= div_d;
      dlf_q     <= dlf_d;
      fifo_en_q <= fifo_en_d;
      trigger_q <= trigger_d;
    end
  end

  ///////////////
  // Baud rate //
  ///////////////

  // tick pulses 16 times per bit. The fraction accumulates, and each time it overflows, one period
  // is a clock longer. A divisor of zero stops the clock.
  logic [16:0] baud_cnt_q, baud_cnt_d;
  logic [5:0]  frac_q, frac_d;
  logic [6:0]  frac_sum;
  logic        tick;

  assign frac_sum = {1'b0, frac_q} + {1'b0, dlf_q};
  assign tick     = (div_q != '0) && (baud_cnt_q == '0);

  always_comb begin
    baud_cnt_d = baud_cnt_q - 17'd1;
    frac_d     = frac_q;
    if (div_write || div_q == '0) begin
      baud_cnt_d = '0;
      frac_d     = '0;
    end else if (tick) begin
      baud_cnt_d = {1'b0, div_q} - 17'd1 + 17'(frac_sum[6]);
      frac_d     = frac_sum[5:0];
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      baud_cnt_q <= '0;
      frac_q     <= '0;
    end else begin
      baud_cnt_q <= baud_cnt_d;
      frac_q     <= frac_d;
    end
  end

  //////////////
  // Transmit //
  //////////////

  logic       loopback, tx_line;
  logic       thr_write, tx_push, tx_pop;
  logic       tx_empty, tx_full, tx_blocked, tx_ready, tx_busy;
  logic [7:0] tx_data;

  assign loopback   = mcr_q[4];
  assign thr_write  = wr & (addr == RegData) & ~dlab;
  // With the FIFOs off, only one byte can wait.
  assign tx_blocked = fifo_en_q ? tx_full : ~tx_empty;
  assign tx_push    = thr_write & ~tx_blocked;
  assign tx_pop     = tx_ready & ~tx_empty & ~tx_clear;

  prim_fifo_sync #(
    .Width(8),
    .Depth(FifoDepth)
  ) u_tx_fifo (
    .clk_i,
    .rst_ni,
    .clear_i(tx_clear),
    .push_i (tx_push),
    .wdata_i(wdata),
    .pop_i  (tx_pop),
    .rdata_o(tx_data),
    .empty_o(tx_empty),
    .full_o (tx_full),
    .count_o()
  );

  uart_tx u_uart_tx (
    .clk_i,
    .rst_ni,
    .tick_i        (tick),
    .data_bits_i   (lcr_q[1:0]),
    .two_stop_i    (lcr_q[2]),
    .parity_en_i   (lcr_q[3]),
    .parity_even_i (lcr_q[4]),
    .parity_stick_i(lcr_q[5]),
    .valid_i       (tx_pop),
    .data_i        (tx_data),
    .ready_o       (tx_ready),
    .busy_o        (tx_busy),
    .tx_o          (tx_line)
  );

  // LCR bit 6 forces a break. In loopback the pin stays idle.
  assign tx_o = loopback | (tx_line & ~lcr_q[6]);

  /////////////
  // Receive //
  /////////////

  logic                  rx_line;
  logic                  rx_valid, rx_full, rx_blocked, rx_empty, rx_push, rx_pop;
  rx_entry_t             rx_new, rx_head;
  logic [CountWidth-1:0] rx_count, trigger_level;
  logic                  overrun_q, overrun_d;
  logic                  head_seen_q, head_seen_d;
  logic [CountWidth-1:0] err_count_q, err_count_d;
  logic                  head_err, head_break, head_frame, head_parity;
  logic                  lsr_read;

  assign rx_line = loopback ? (tx_line & ~lcr_q[6]) : rx_i;

  uart_rx u_uart_rx (
    .clk_i,
    .rst_ni,
    .tick_i        (tick),
    .data_bits_i   (lcr_q[1:0]),
    .parity_en_i   (lcr_q[3]),
    .parity_even_i (lcr_q[4]),
    .parity_stick_i(lcr_q[5]),
    .rx_i          (rx_line),
    .valid_o       (rx_valid),
    .data_o        (rx_new.data),
    .parity_err_o  (rx_new.parity_err),
    .frame_err_o   (rx_new.frame_err),
    .break_o       (rx_new.break_seen)
  );

  assign rx_blocked = fifo_en_q ? rx_full : ~rx_empty;
  assign rx_push    = rx_valid & ~rx_blocked;
  assign rx_pop     = rd & (addr == RegData) & ~dlab & ~rx_empty;

  prim_fifo_sync #(
    .Width($bits(rx_entry_t)),
    .Depth(FifoDepth)
  ) u_rx_fifo (
    .clk_i,
    .rst_ni,
    .clear_i(rx_clear),
    .push_i (rx_push),
    .wdata_i(rx_new),
    .pop_i  (rx_pop),
    .rdata_o(rx_head),
    .empty_o(rx_empty),
    .full_o (rx_full),
    .count_o(rx_count)
  );

  // Error flags belong to the byte at the head of the FIFO, and reading LSR clears them.
  assign lsr_read    = rd & (addr == RegLsr);
  assign head_err    = |{rx_head.break_seen, rx_head.frame_err, rx_head.parity_err};
  assign head_break  = ~rx_empty & ~head_seen_q & rx_head.break_seen;
  assign head_frame  = ~rx_empty & ~head_seen_q & rx_head.frame_err;
  assign head_parity = ~rx_empty & ~head_seen_q & rx_head.parity_err;

  always_comb begin
    overrun_d = overrun_q;
    if (lsr_read) begin
      overrun_d = 1'b0;
    end
    if (rx_valid && rx_blocked && !rx_clear) begin
      overrun_d = 1'b1;
    end

    head_seen_d = head_seen_q;
    if (rx_pop || rx_clear) begin
      head_seen_d = 1'b0;
    end else if (lsr_read && !rx_empty) begin
      head_seen_d = 1'b1;
    end

    // Bytes in the FIFO whose errors have not been read yet
    err_count_d = err_count_q;
    if (rx_clear) begin
      err_count_d = '0;
    end else begin
      if (rx_push && |{rx_new.break_seen, rx_new.frame_err, rx_new.parity_err}) begin
        err_count_d = err_count_d + CountWidth'(1);
      end
      if ((lsr_read || rx_pop) && !rx_empty && !head_seen_q && head_err) begin
        err_count_d = err_count_d - CountWidth'(1);
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      overrun_q   <= 1'b0;
      head_seen_q <= 1'b0;
      err_count_q <= '0;
    end else begin
      overrun_q   <= overrun_d;
      head_seen_q <= head_seen_d;
      err_count_q <= err_count_d;
    end
  end

  ////////////////
  // Interrupts //
  ////////////////

  // A byte that waits below the trigger level for about four character times raises a timeout.
  localparam logic [9:0] TimeoutTicks = 10'd640;

  logic [9:0] timeout_cnt_q, timeout_cnt_d;
  logic       timeout;
  logic       thre_pending_q, thre_pending_d;
  logic       tx_empty_q;
  logic       int_line, int_data, int_timeout, int_thre;
  logic [3:0] iir_id;
  logic       iir_read;

  always_comb begin
    unique case (trigger_q)
      2'd0:    trigger_level = CountWidth'(1);
      2'd1:    trigger_level = CountWidth'(4);
      2'd2:    trigger_level = CountWidth'(8);
      default: trigger_level = CountWidth'(14);
    endcase
    if (!fifo_en_q) begin
      trigger_level = CountWidth'(1);
    end
  end

  assign timeout = (timeout_cnt_q == TimeoutTicks);

  always_comb begin
    timeout_cnt_d = timeout_cnt_q;
    if (rx_empty || rx_pop || rx_push || rx_clear) begin
      timeout_cnt_d = '0;
    end else if (tick && !timeout) begin
      timeout_cnt_d = timeout_cnt_q + 10'd1;
    end
  end

  assign int_line    = ier_q[2] & (overrun_q | head_break | head_frame | head_parity);
  assign int_data    = ier_q[0] & (rx_count >= trigger_level);
  assign int_timeout = ier_q[0] & fifo_en_q & timeout;
  assign int_thre    = ier_q[1] & thre_pending_q;

  always_comb begin
    iir_id = 4'b0001;
    if (int_line) begin
      iir_id = 4'b0110;
    end else if (int_data) begin
      iir_id = 4'b0100;
    end else if (int_timeout) begin
      iir_id = 4'b1100;
    end else if (int_thre) begin
      iir_id = 4'b0010;
    end
  end

  // The transmitter-empty interrupt is raised when the FIFO becomes empty, or when it is enabled
  // while the FIFO is empty. Writing a byte or reading it from IIR clears it.
  assign iir_read = rd & (addr == RegIir);

  always_comb begin
    thre_pending_d = thre_pending_q;
    if (iir_read && iir_id == 4'b0010) begin
      thre_pending_d = 1'b0;
    end
    if ((tx_empty && !tx_empty_q) || (tx_empty && ier_d[1] && !ier_q[1])) begin
      thre_pending_d = 1'b1;
    end
    if (thr_write) begin
      thre_pending_d = 1'b0;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      timeout_cnt_q  <= '0;
      thre_pending_q <= 1'b0;
      tx_empty_q     <= 1'b1;
    end else begin
      timeout_cnt_q  <= timeout_cnt_d;
      thre_pending_q <= thre_pending_d;
      tx_empty_q     <= tx_empty;
    end
  end

  assign irq_o = ~iir_id[0];

  ///////////////
  // Read data //
  ///////////////

  always_comb begin
    rdata = '0;
    unique case (addr)
      RegData: rdata = dlab ? div_q[7:0] : (rx_empty ? '0 : rx_head.data);
      RegIer:  rdata = dlab ? div_q[15:8] : {4'b0, ier_q};
      RegIir:  rdata = {{2{fifo_en_q}}, 2'b00, iir_id};
      RegLcr:  rdata = lcr_q;
      RegMcr:  rdata = {3'b000, mcr_q};
      RegLsr:  rdata = {fifo_en_q & (err_count_q != '0), tx_empty & ~tx_busy, tx_empty, head_break,
                        head_frame, head_parity, overrun_q, ~rx_empty};
      // In loopback, the modem outputs drive the modem inputs.
      RegMsr:  rdata = loopback ? {mcr_q[3], mcr_q[2], mcr_q[0], mcr_q[1], 4'b0000} : 8'hB0;
      RegScr:  rdata = scr_q;
      RegDlf:  rdata = {2'b00, dlf_q};
      default: rdata = '0;
    endcase
    if (apb_i.paddr[11:8] != '0) begin
      rdata = '0;
    end
  end

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;
  assign apb_o.prdata  = {24'b0, rdata};

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pwdata[31:8], apb_i.pstrb[3:1]};

endmodule
