// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The receiver never writes to a buffer that the CPU owns, hands the buffers over in turn, and reports
// each frame in one way only. This holds for every input, including nonsense from the PHY.

module fv_eth_rx (
  input logic                 clk_i,
  input pano_g1_pkg::mii_rx_t mii_i,
  input logic                 enable_i,
  input logic                 promiscuous_i,
  input logic [47:0]          mac_i,
  input logic [1:0]           free_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  logic        done, done_idx, bad, drop, we;
  logic [10:0] done_len;
  logic [9:0]  addr;
  logic [31:0] wdata;
  logic [1:0]  full;

  eth_rx #(
    .BufWords(512)
  ) dut (
    .clk_i,
    .rst_ni     (rst_n),
    .mii_i,
    .enable_i,
    .promiscuous_i,
    .mac_i,
    .full_i     (full),
    .done_o     (done),
    .done_idx_o (done_idx),
    .done_len_o (done_len),
    .bad_o      (bad),
    .drop_o     (drop),
    .ram_we_o   (we),
    .ram_addr_o (addr),
    .ram_wdata_o(wdata)
  );

  logic next_idx;

  // As in apb_eth: a finished frame fills its buffer, and the CPU frees it at any later time.
  always @(posedge clk_i) begin
    if (!rst_n) begin
      full     <= 2'b00;
      next_idx <= 1'b0;
    end else begin
      for (int i = 0; i < 2; i++) begin
        if (done && done_idx == 1'(i)) full[i] <= 1'b1;
        else if (free_i[i]) full[i] <= 1'b0;
      end
      if (done) next_idx <= ~done_idx;
    end

    if (rst_n) begin
      Kept_A:   assert (!we || !full[addr[9]]);
      NotLate_A: assert (!(we && done && addr[9] == done_idx));
      Free_A:   assert (!done || !full[done_idx]);
      Turns_A:  assert (!done || done_idx == next_idx);
      Length_A: assert (!done || (done_len >= 11'd60 && done_len <= 11'd1514));
      OneWay_A: assert (!(done && bad) && !(done && drop) && !(bad && drop));
      // Facts about the block's registers that the proof needs
      Turn_A:   assert (dut.buf_q == (done ? ~done_idx : next_idx));
      if (dut.state_q == 2'd2 && dut.store_q) Store_A: assert (!full[dut.buf_q]);
      if (we) begin
        Lag_A:  assert (dut.store_q && (addr[9] == dut.buf_q));
        Lag2_A: assert (dut.state_q == 2'd2);
      end
      Bad_C: cover (bad);
    end
  end

endmodule
