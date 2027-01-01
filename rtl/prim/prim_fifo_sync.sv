// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Synchronous FIFO with a combinational read port. Depth must be a power of two.
//
// Pushing when full and popping when empty are ignored.

module prim_fifo_sync #(
  parameter int unsigned  Width      = 8,
  parameter int unsigned  Depth      = 16,
  localparam int unsigned PtrWidth   = $clog2(Depth),
  localparam int unsigned CountWidth = PtrWidth + 1
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,
  input  logic                  clear_i,

  input  logic                  push_i,
  input  logic [Width-1:0]      wdata_i,
  input  logic                  pop_i,
  output logic [Width-1:0]      rdata_o,

  output logic                  empty_o,
  output logic                  full_o,
  output logic [CountWidth-1:0] count_o
);

  logic [Width-1:0]      mem [Depth];
  logic [PtrWidth-1:0]   wptr_q, wptr_d, rptr_q, rptr_d;
  logic [CountWidth-1:0] count_q, count_d;
  logic                  push, pop;

  assign empty_o = (count_q == '0);
  assign full_o  = (count_q == CountWidth'(Depth));
  assign count_o = count_q;
  assign push    = push_i & ~full_o & ~clear_i;
  assign pop     = pop_i & ~empty_o & ~clear_i;

  always_comb begin
    wptr_d  = wptr_q + PtrWidth'(push);
    rptr_d  = rptr_q + PtrWidth'(pop);
    count_d = count_q + CountWidth'(push) - CountWidth'(pop);
    if (clear_i) begin
      wptr_d  = '0;
      rptr_d  = '0;
      count_d = '0;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wptr_q  <= '0;
      rptr_q  <= '0;
      count_q <= '0;
    end else begin
      wptr_q  <= wptr_d;
      rptr_q  <= rptr_d;
      count_q <= count_d;
    end
  end

  // The storage has no reset so that it can use distributed RAM.
  always_ff @(posedge clk_i) begin
    if (push) begin
      mem[wptr_q] <= wdata_i;
    end
  end

  assign rdata_o = mem[rptr_q];

endmodule
