// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The watchdog resets exactly 2^(WIDTH + 1) clocks after it was last fed or started, for every width.
// WIDTH must not change while it runs.

module fv_wdt (
  input logic                   clk_i,
  input pano_soc_pkg::apb_req_t apb_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::apb_rsp_t rsp;
  logic                   wdt_rst;

  apb_wdt dut (
    .clk_i,
    .rst_por_ni(rst_n),
    .rst_ni    (rst_n & ~wdt_rst),   // as in pano_soc
    .apb_i,
    .apb_o     (rsp),
    .wdt_rst_o (wdt_rst)
  );

  logic        write, feed, expire, on1, on2, caused, rst_due;
  logic [4:0]  width;
  logic [32:0] age;     // clocks since it was fed or started
  logic [1:0]  reg_idx;
  assign reg_idx = apb_i.paddr[3:2];
  assign write   = apb_i.psel & apb_i.penable & apb_i.pwrite & apb_i.pstrb[0] &
                   (apb_i.paddr[11:4] == 8'd0) & rst_n & ~wdt_rst;
  assign feed    = write & (reg_idx == 2'd0) & apb_i.pwdata[2];
  assign expire  = (on1 | on2) & (age == (33'd2 << width) - 33'd1) & ~feed;

  always_comb begin
    if (on1 | on2) assume (!(write && reg_idx == 2'd3));
  end

  always @(posedge clk_i) begin
    if (!rst_n || wdt_rst) begin
      on1   <= 1'b0;
      on2   <= 1'b0;
      width <= 5'd31;
      age   <= '0;
    end else begin
      if (write && reg_idx == 2'd0) on1 <= apb_i.pwdata[1];
      if (write && reg_idx == 2'd1) on2 <= apb_i.pwdata[0];
      if (write && reg_idx == 2'd3) width <= apb_i.pwdata[4:0];
      age <= (feed || expire || !(on1 | on2)) ? '0 : age + 33'd1;
    end
    rst_due <= rst_n & ~wdt_rst & expire;
    if (!rst_n) caused <= 1'b0;
    else if (wdt_rst) caused <= 1'b1;
    else if (write && reg_idx == 2'd0 && apb_i.pwdata[3]) caused <= 1'b0;

    if (rst_n) begin
      Reset_A: assert (wdt_rst == rst_due);
      Cause_A: assert (dut.was_reset_q == caused);
      Reset_C: cover (wdt_rst && caused);
      if (!wdt_rst) begin
        // The hardware counts the same time in two halves.
        Halves_A: assert (age == 33'(dut.timer_q) + (dut.expired_q ? 33'd1 << width : 33'd0));
        Range_A:  assert (33'(dut.timer_q) < 33'd1 << width);
        Regs_A:   assert ({dut.en1_q, dut.en2_q, dut.width_q} == {on1, on2, width});
      end
    end
  end

endmodule
