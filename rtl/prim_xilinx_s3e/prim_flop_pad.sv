// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Registers for output pins, one for each pin.
//
// The FPGA can place a register at the pin itself only if it drives nothing else. Synthesis would share
// one register between pins with the same value, so these are cells that it does not touch.

module prim_flop_pad #(
  parameter int unsigned        Width = 1,
  parameter logic [Width-1:0]   Init  = '0   // value at power-on
) (
  input  logic             clk_i,
  input  logic [Width-1:0] d_i,
  output logic [Width-1:0] q_o
);

  for (genvar i = 0; i < Width; i++) begin : gen_pin
    (* keep *)
    FDRE #(
      .INIT(Init[i])
    ) u_flop (
      .C (clk_i),
      .CE(1'b1),
      .R (1'b0),
      .D (d_i[i]),
      .Q (q_o[i])
    );
  end

endmodule
