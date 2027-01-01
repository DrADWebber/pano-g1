// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// FIFO flag and count rules. Bound to every prim_fifo_sync.

module fifo_props #(
  parameter int unsigned Depth      = 16,
  parameter int unsigned CountWidth = 5
) (
  input logic                  clk_i,
  input logic                  rst_ni,
  input logic                  clear_i,
  input logic                  push_i,
  input logic                  pop_i,
  input logic                  empty_o,
  input logic                  full_o,
  input logic [CountWidth-1:0] count_o
);

  // Registers and inputs hold random values until the first reset, so wait for it.
  logic armed = 1'b0;
  always @(posedge clk_i) begin
    if (!rst_ni) armed <= 1'b1;
  end

  a_range: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      count_o <= CountWidth'(Depth));
  a_empty: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      empty_o == (count_o == '0));
  a_full:  assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      full_o == (count_o == CountWidth'(Depth)));
  a_clear: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed) clear_i |=> empty_o);
  a_push:  assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (push_i && !full_o && !clear_i && !(pop_i && !empty_o)) |=>
      count_o == $past(count_o) + CountWidth'(1));

  c_full: cover property (@(posedge clk_i) disable iff (!rst_ni || !armed) full_o);

endmodule
