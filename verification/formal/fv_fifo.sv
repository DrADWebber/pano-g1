// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The FIFO delivers every accepted word once, in order, and its flags match its contents.

module fv_fifo #(
  parameter int unsigned Depth = 4
) (
  input logic       clk_i,
  input logic       clear_i,
  input logic       push_i,
  input logic       pop_i,
  input logic       follow_i,
  input logic [3:0] wdata_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  localparam int unsigned CountWidth = $clog2(Depth) + 1;

  logic [3:0]            rdata;
  logic                  empty, full;
  logic [CountWidth-1:0] count;

  prim_fifo_sync #(
    .Width(4),
    .Depth(Depth)
  ) dut (
    .clk_i,
    .rst_ni (rst_n),
    .clear_i,
    .push_i,
    .wdata_i,
    .pop_i,
    .rdata_o(rdata),
    .empty_o(empty),
    .full_o (full),
    .count_o(count)
  );

  // Reference: how many words there are, and the place in the queue of one word that is followed. The word
  // is chosen freely, so it stands for all of them.
  logic [CountWidth-1:0] num_q, ahead_q;
  logic                  follow_q;
  logic [3:0]            word_q;
  logic                  push, pop;
  assign push = push_i & (num_q != CountWidth'(Depth)) & ~clear_i;
  assign pop  = pop_i & (num_q != '0) & ~clear_i;

  // The followed word's place in the storage
  logic [CountWidth-2:0] place;
  logic [3:0]            stored;
  assign place  = dut.rptr_q + ahead_q[CountWidth-2:0];
  assign stored = dut.mem[place];

  always @(posedge clk_i) begin
    if (!rst_n || clear_i) begin
      num_q    <= '0;
      follow_q <= 1'b0;
    end else begin
      num_q <= num_q + CountWidth'(push) - CountWidth'(pop);
      if (follow_q) begin
        if (pop) begin
          ahead_q  <= ahead_q - CountWidth'(1);
          follow_q <= (ahead_q != '0);
        end
      end else if (push && follow_i) begin
        follow_q <= 1'b1;
        ahead_q  <= num_q - CountWidth'(pop);
        word_q   <= wdata_i;
      end
    end

    if (rst_n) begin
      Count_A: assert (count == num_q && num_q <= CountWidth'(Depth));
      Empty_A: assert (empty == (num_q == '0));
      Full_A:  assert (full == (num_q == CountWidth'(Depth)));
      if (follow_q && ahead_q == '0) Data_A: assert (!empty && rdata == word_q);
      // Facts about the storage that the proof needs
      Wrap_A: assert ((CountWidth-1)'(dut.wptr_q - dut.rptr_q) == num_q[CountWidth-2:0]);
      if (follow_q) begin
        Ahead_A: assert (ahead_q < num_q);
        Word_A:  assert (stored == word_q);
      end
      Full_C:  cover (full && push_i && pop_i && follow_q && ahead_q == '0);
    end
  end

endmodule
