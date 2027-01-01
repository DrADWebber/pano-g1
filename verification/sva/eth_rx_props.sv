// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The receiver must never write to a buffer that the CPU still owns.

module eth_rx_props #(
  parameter int unsigned AddrWidth = 10
) (
  input logic                 clk_i,
  input logic                 rst_ni,
  input logic [1:0]           full_i,
  input logic                 ram_we_o,
  input logic [AddrWidth-1:0] ram_addr_o,
  input logic                 done_o,
  input logic                 bad_o,
  input logic                 drop_o
);

  logic armed = 1'b0;
  always @(posedge clk_i) if (!rst_ni) armed <= 1'b1;

  FullBufferKept_A: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
    ram_we_o |-> !full_i[ram_addr_o[AddrWidth-1]]);

  OneResult_A: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
    $onehot0({done_o, bad_o, drop_o}));

  BothBuffersFull_C: cover property (@(posedge clk_i) disable iff (!rst_ni || !armed)
    full_i == 2'b11);

endmodule
