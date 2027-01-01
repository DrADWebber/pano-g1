// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Watchdog with the registers of the Xilinx AXI Timebase Watchdog (PG128), for Zephyr's
// "xlnx,xps-timebase-wdt-1.00.a" driver.
//
//   0x0 TWCSR0  bit 3 WRS: the watchdog caused the last reset (write 1 to clear)
//               bit 2 WDS: the timer has expired once (write 1 to clear and restart the timer)
//               bit 1 EWDT1: enable       bit 0 EWDT2: second enable, read only here
//   0x4 TWCSR1  bit 0 EWDT2
//   0x8 TBR     timer value, read only
//   0xC MWR     bits 4:0 timer width: the timer expires after 2^width clocks
//
// The watchdog runs while either enable is set. The first expiry sets WDS and the second one resets
// the CPU subsystem, so the timeout is 2^(width + 1) clocks.
//
// WRS must survive the reset that the watchdog causes, so it uses the power-on reset.

module apb_wdt (
  input  logic                   clk_i,
  input  logic                   rst_por_ni,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   wdt_rst_o   // one clock long, straight from a register
);

  localparam logic [9:0] RegCsr0  = 10'd0;
  localparam logic [9:0] RegCsr1  = 10'd1;
  localparam logic [9:0] RegTimer = 10'd2;
  localparam logic [9:0] RegWidth = 10'd3;

  logic        wr;
  logic [9:0]  addr;
  logic        en1_q, en2_q, expired_q, was_reset_q, rst_q;
  logic [4:0]  width_q;
  logic [31:0] timer_q;
  logic        running, feed, wrap;

  assign addr    = apb_i.paddr[11:2];
  assign wr      = apb_i.psel & apb_i.penable & apb_i.pwrite & apb_i.pstrb[0];
  assign running = en1_q | en2_q;
  assign feed    = wr & (addr == RegCsr0) & apb_i.pwdata[2];
  assign wrap    = running & (timer_q == ((32'd1 << width_q) - 32'd1));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en1_q     <= 1'b0;
      en2_q     <= 1'b0;
      expired_q <= 1'b0;
      width_q   <= 5'd31;
      timer_q   <= '0;
    end else begin
      if (wr && addr == RegCsr0) begin
        en1_q <= apb_i.pwdata[1];
      end
      if (wr && addr == RegCsr1) begin
        en2_q <= apb_i.pwdata[0];
      end
      if (wr && addr == RegWidth) begin
        width_q <= apb_i.pwdata[4:0];
      end
      if (feed || !running) begin
        timer_q   <= '0;
        expired_q <= 1'b0;
      end else if (wrap) begin
        timer_q   <= '0;
        expired_q <= 1'b1;
      end else begin
        timer_q <= timer_q + 32'd1;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      rst_q       <= 1'b0;
      was_reset_q <= 1'b0;
    end else begin
      rst_q <= wrap & expired_q & ~feed & ~rst_q;
      if (rst_q) begin
        was_reset_q <= 1'b1;
      end else if (wr && addr == RegCsr0 && apb_i.pwdata[3]) begin
        was_reset_q <= 1'b0;
      end
    end
  end

  assign wdt_rst_o = rst_q;

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;

  always_comb begin
    unique case (addr)
      RegCsr0:  apb_o.prdata = {28'd0, was_reset_q, expired_q, en1_q, en2_q};
      RegCsr1:  apb_o.prdata = {31'd0, en2_q};
      RegTimer: apb_o.prdata = timer_q;
      RegWidth: apb_o.prdata = {27'd0, width_q};
      default:  apb_o.prdata = '0;
    endcase
  end

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pwdata[31:5], apb_i.pstrb[3:1]};

endmodule
