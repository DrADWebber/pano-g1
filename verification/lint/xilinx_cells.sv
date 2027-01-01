// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Empty versions of the Xilinx cells that the design uses, so that the other tools can check their
// connections. Only the ports and parameters matter. ISE has the real ones.

module IBUFG (
  input  logic I,
  output logic O
);
endmodule

module BUFG (
  input  logic I,
  output logic O
);
endmodule

module ODDR2 #(
  parameter       DDR_ALIGNMENT = "NONE",
  parameter logic INIT          = 1'b0,
  parameter       SRTYPE        = "SYNC"
) (
  input  logic C0,
  input  logic C1,
  input  logic CE,
  input  logic D0,
  input  logic D1,
  input  logic R,
  input  logic S,
  output logic Q
);
endmodule

module DCM_SP #(
  parameter real CLKIN_PERIOD       = 10.0,
  parameter      CLKIN_DIVIDE_BY_2  = "FALSE",
  parameter      CLK_FEEDBACK       = "1X",
  parameter real CLKDV_DIVIDE       = 2.0,
  parameter int  CLKFX_MULTIPLY     = 4,
  parameter int  CLKFX_DIVIDE       = 1,
  parameter      CLKOUT_PHASE_SHIFT = "NONE",
  parameter      DESKEW_ADJUST      = "SYSTEM_SYNCHRONOUS",
  parameter      STARTUP_WAIT       = "FALSE"
) (
  input  logic       CLKIN,
  input  logic       CLKFB,
  input  logic       RST,
  input  logic       DSSEN,
  input  logic       PSCLK,
  input  logic       PSEN,
  input  logic       PSINCDEC,
  output logic       CLK0,
  output logic       CLK90,
  output logic       CLK180,
  output logic       CLK270,
  output logic       CLK2X,
  output logic       CLK2X180,
  output logic       CLKDV,
  output logic       CLKFX,
  output logic       CLKFX180,
  output logic       LOCKED,
  output logic       PSDONE,
  output logic [7:0] STATUS
);
endmodule

module FDRE #(
  parameter logic INIT = 1'b0
) (
  input  logic C,
  input  logic CE,
  input  logic R,
  input  logic D,
  output logic Q
);
endmodule
