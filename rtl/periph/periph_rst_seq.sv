// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Power-on reset sequencer for an external chip: holds the chip in reset, releases it, then waits
// before reporting that it is ready for use.

module periph_rst_seq #(
  parameter int unsigned HoldCycles = 25_000,
  parameter int unsigned WaitCycles = 25_000
) (
  input  logic clk_i,
  input  logic rst_ni,
  output logic chip_rst_no,
  output logic ready_o
);

  localparam int unsigned TotalCycles = HoldCycles + WaitCycles;
  localparam int unsigned CntWidth    = $clog2(TotalCycles + 1);

  logic [CntWidth-1:0] cnt_q, cnt_d;
  logic                chip_rst_nq, ready_q;

  assign cnt_d = (cnt_q == CntWidth'(TotalCycles)) ? cnt_q : cnt_q + CntWidth'(1);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cnt_q       <= '0;
      chip_rst_nq <= 1'b0;
      ready_q     <= 1'b0;
    end else begin
      cnt_q       <= cnt_d;
      chip_rst_nq <= (cnt_q >= CntWidth'(HoldCycles));
      ready_q     <= (cnt_q == CntWidth'(TotalCycles));
    end
  end

  assign chip_rst_no = chip_rst_nq;
  assign ready_o     = ready_q;

endmodule
