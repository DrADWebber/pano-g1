// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Every frame has a full preamble, the right length after padding, zeros as padding, and at least 96 bit
// times before the next one. This holds for every length up to 1514 bytes.

module fv_eth_tx (
  input logic        clk_i,
  input logic        start_i,
  input logic [31:0] ram_rdata_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  logic [10:0]          len;                  // never changes, so it can be any length
  logic                 busy, start, done;
  logic [8:0]           ram_addr;
  pano_g1_pkg::mii_tx_t mii;
  assign start = start_i & ~busy & rst_n;

  eth_tx #(
    .BufWords(512)
  ) dut (
    .clk_i,
    .rst_ni     (rst_n),
    .mii_o      (mii),
    .start_i    (start),
    .len_i      (len),
    .done_o     (done),
    .ram_addr_o (ram_addr),
    .ram_rdata_i(ram_rdata_i)
  );

  always_comb assume (len <= 11'd1514);

  logic        en_q;
  logic [11:0] sent;        // nibbles of this frame before this one
  logic [5:0]  low;         // idle clocks before this one, saturating
  logic [11:0] payload, total, seen;
  assign payload = (len < 11'd60) ? 12'd120 : {len, 1'b0};
  assign total   = 12'd16 + payload + 12'd8;
  assign seen    = sent + 12'(mii.en);

  always @(posedge clk_i) begin
    len <= len;
    if (!rst_n) begin
      busy <= 1'b0;
      en_q <= 1'b0;
      sent <= '0;
      low  <= 6'd63;
    end else begin
      if (start) busy <= 1'b1;
      else if (done) busy <= 1'b0;
      en_q <= mii.en;
      sent <= mii.en ? sent + 12'd1 : (start ? 12'd0 : sent);
      low  <= mii.en ? 6'd0 : (low == 6'd63 ? low : low + 6'd1);
    end

    if (rst_n) begin
      Gap_A:    assert (!(mii.en && !en_q) || low >= 6'd24);
      Length_A: assert (!(en_q && !mii.en) || sent == total);
      Quiet_A:  assert (mii.en || mii.d == 4'd0);
      if (mii.en) begin
        Preamble_A: assert (sent >= 12'd16 || mii.d == (sent == 12'd15 ? 4'hD : 4'h5));
        Padding_A:  assert (sent < 12'd16 + {len, 1'b0} || sent >= 12'd136 || len >= 11'd60 ||
                            mii.d == 4'd0);
      end
      // Facts about the block's registers that the proof needs. The pins are one clock behind them.
      unique case (dut.state_q)
        3'd0: Idle_A: assert (!mii.en && (low >= 6'd23) && !busy);
        3'd1: Pre_A:  assert (busy && dut.cnt_q < 12'd16 && seen == dut.cnt_q &&
                              mii.en == (dut.cnt_q != 0) && (mii.en || low >= 6'd24));
        3'd2: Dat_A:  assert (busy && dut.cnt_q < payload && seen == dut.cnt_q + 12'd16 && mii.en);
        3'd3: Fcs_A:  assert (busy && dut.cnt_q < 12'd8 && seen == dut.cnt_q + 12'd16 + payload &&
                              mii.en);
        default: begin
          End_A: assert (busy && dut.state_q == 3'd4 && dut.cnt_q < 12'd24 && seen == total &&
                         mii.en == (dut.cnt_q == 0));
          Low_A: assert (mii.en || low == 6'(dut.cnt_q - 12'd1));
        end
      endcase
      if (en_q && mii.en) En_A: assert (sent != 0);
      Start_C: cover (mii.en && sent == 12'd20);
    end
  end

endmodule
