// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// SPI controller with the registers of the OpenCores Simple SPI core, so Zephyr's
// "opencores,spi-simple" driver can use it. Registers are 32 bits apart and use only the low byte.
//
//   0x00 SPCR  bit 6 enable, bit 3 CPOL, bit 2 CPHA, bits 1:0 clock divider, low part
//   0x04 SPSR  bit 7 transfer done (write 1 to clear), bit 6 write collision (write 1 to clear),
//              bit 3 write FIFO full, bit 2 write FIFO empty, bit 1 read FIFO full,
//              bit 0 read FIFO empty
//   0x08 SPDR  write to send a byte, read to take a received byte
//   0x0C SPER  bits 1:0 clock divider, high part
//   0x10 SPSS  bit 0 drives chip select low
//
// Both FIFOs hold 4 bytes. There is no interrupt. The transmitter waits while the read FIFO is
// full, so no received byte is lost.

module apb_spi (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,

  output logic                   spi_cs_no,
  output logic                   spi_sck_o,
  output logic                   spi_mosi_o,
  // Not synchronized: the flash changes this pin on our own clock's edges.
  input  logic                   spi_miso_i
);

  localparam logic [9:0] RegCtrl   = 10'd0;
  localparam logic [9:0] RegStatus = 10'd1;
  localparam logic [9:0] RegData   = 10'd2;
  localparam logic [9:0] RegExt    = 10'd3;
  localparam logic [9:0] RegSelect = 10'd4;

  logic       wr, rd;
  logic [9:0] addr;
  logic [7:0] wdata, rdata;

  assign addr  = apb_i.paddr[11:2];
  assign wr    = apb_i.psel & apb_i.penable & apb_i.pwrite & apb_i.pstrb[0];
  assign rd    = apb_i.psel & apb_i.penable & ~apb_i.pwrite;
  assign wdata = apb_i.pwdata[7:0];

  logic       enable_q, cpol_q, cpha_q, select_q;
  logic [1:0] div_lo_q, div_hi_q;
  logic       done_q, collision_q;

  // Clocks in half an SPI clock period, less one
  logic [10:0] half_period;

  always_comb begin
    unique case ({div_hi_q, div_lo_q})
      4'b0000: half_period = 11'd0;
      4'b0001: half_period = 11'd1;
      4'b0100: half_period = 11'd3;
      4'b0010: half_period = 11'd7;
      4'b0011: half_period = 11'd15;
      4'b0101: half_period = 11'd31;
      4'b0110: half_period = 11'd63;
      4'b0111: half_period = 11'd127;
      4'b1000: half_period = 11'd255;
      4'b1001: half_period = 11'd511;
      4'b1010: half_period = 11'd1023;
      default: half_period = 11'd2047;
    endcase
  end

  ///////////
  // FIFOs //
  ///////////

  logic       tx_push, tx_pop, tx_empty, tx_full;
  logic       rx_push, rx_pop, rx_empty, rx_full;
  logic [7:0] tx_data, rx_data, shift_q, shift_d;

  assign tx_push = wr & (addr == RegData) & enable_q & ~tx_full;
  assign rx_pop  = rd & (addr == RegData) & ~rx_empty;

  prim_fifo_sync #(
    .Width(8),
    .Depth(4)
  ) u_tx_fifo (
    .clk_i,
    .rst_ni,
    .clear_i(~enable_q),
    .push_i (tx_push),
    .wdata_i(wdata),
    .pop_i  (tx_pop),
    .rdata_o(tx_data),
    .empty_o(tx_empty),
    .full_o (tx_full),
    .count_o()
  );

  prim_fifo_sync #(
    .Width(8),
    .Depth(4)
  ) u_rx_fifo (
    .clk_i,
    .rst_ni,
    .clear_i(~enable_q),
    .push_i (rx_push),
    .wdata_i(shift_q),
    .pop_i  (rx_pop),
    .rdata_o(rx_data),
    .empty_o(rx_empty),
    .full_o (rx_full),
    .count_o()
  );

  /////////////
  // Shifter //
  /////////////

  // A byte takes 16 half periods. Even steps end at the clock's leading edge and odd steps at its
  // trailing edge. CPHA selects which of them samples; the other one shifts.
  typedef enum logic [1:0] {
    StIdle,
    StShift,
    StStore
  } state_e;

  state_e      state_q, state_d;
  logic [3:0]  step_q, step_d;
  logic [10:0] cnt_q, cnt_d;
  logic        sck_q, sck_d;
  logic        mosi_q, mosi_d;
  logic        step_end;

  assign step_end = (cnt_q == '0);

  always_comb begin
    state_d = state_q;
    step_d  = step_q;
    cnt_d   = cnt_q;
    sck_d   = sck_q;
    mosi_d  = mosi_q;
    shift_d = shift_q;
    tx_pop  = 1'b0;
    rx_push = 1'b0;

    unique case (state_q)
      StIdle: begin
        sck_d = cpol_q;
        if (enable_q && !tx_empty && !rx_full) begin
          tx_pop  = 1'b1;
          shift_d = tx_data;
          step_d  = '0;
          cnt_d   = half_period;
          state_d = StShift;
          if (!cpha_q) begin
            mosi_d = tx_data[7];
          end
        end
      end
      StShift: begin
        cnt_d = cnt_q - 11'd1;
        if (step_end) begin
          cnt_d  = half_period;
          step_d = step_q + 4'd1;
          sck_d  = ~sck_q;
          if (step_q[0] == cpha_q) begin
            shift_d = {shift_q[6:0], spi_miso_i};
          end else if (cpha_q || step_q != 4'd15) begin
            mosi_d = shift_q[7];
          end
          if (step_q == 4'd15) begin
            state_d = StStore;
          end
        end
      end
      default: begin
        rx_push = 1'b1;
        state_d = StIdle;
      end
    endcase

    if (!enable_q) begin
      state_d = StIdle;
      sck_d   = cpol_q;
      rx_push = 1'b0;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StIdle;
      step_q  <= '0;
      cnt_q   <= '0;
      sck_q   <= 1'b0;
      mosi_q  <= 1'b0;
      shift_q <= '0;
    end else begin
      state_q <= state_d;
      step_q  <= step_d;
      cnt_q   <= cnt_d;
      sck_q   <= sck_d;
      mosi_q  <= mosi_d;
      shift_q <= shift_d;
    end
  end

  assign spi_cs_no  = ~select_q;
  assign spi_sck_o  = sck_q;
  assign spi_mosi_o = mosi_q;

  ///////////////
  // Registers //
  ///////////////

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      enable_q    <= 1'b0;
      cpol_q      <= 1'b0;
      cpha_q      <= 1'b0;
      div_lo_q    <= '0;
      div_hi_q    <= '0;
      select_q    <= 1'b0;
      done_q      <= 1'b0;
      collision_q <= 1'b0;
    end else begin
      if (wr) begin
        unique case (addr)
          RegCtrl: begin
            enable_q <= wdata[6];
            cpol_q   <= wdata[3];
            cpha_q   <= wdata[2];
            div_lo_q <= wdata[1:0];
          end
          RegStatus: begin
            done_q      <= done_q & ~wdata[7];
            collision_q <= collision_q & ~wdata[6];
          end
          RegExt:    div_hi_q <= wdata[1:0];
          RegSelect: select_q <= wdata[0];
          default: ;
        endcase
      end
      if (rx_push) begin
        done_q <= 1'b1;
      end
      if (wr && addr == RegData && tx_full) begin
        collision_q <= 1'b1;
      end
    end
  end

  always_comb begin
    unique case (addr)
      RegCtrl:   rdata = {1'b0, enable_q, 1'b0, 1'b1, cpol_q, cpha_q, div_lo_q};
      RegStatus: rdata = {done_q, collision_q, 2'b00, tx_full, tx_empty, rx_full, rx_empty};
      RegData:   rdata = rx_data;
      RegExt:    rdata = {6'd0, div_hi_q};
      RegSelect: rdata = {7'd0, select_q};
      default:   rdata = '0;
    endcase
  end

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;
  assign apb_o.prdata  = 32'(rdata);

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pwdata[31:8], apb_i.pstrb[3:1]};

endmodule
