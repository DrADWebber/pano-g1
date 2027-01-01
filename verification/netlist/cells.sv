// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The Spartan-3E cells of an ISE netlist without delays, for running a placed and routed design in Verilator. They do
// what the Spartan-3 libraries guide says, as far as this design uses it. ISE's own models are too slow for this.
// Wires, gates and LUTs are not here, because convert_netlist.py replaces them.
// The block RAMs always read the old data during a write, so the converter checks that ISE set them up that way.

`timescale 1ns / 1ps

// Pads
module X_IPAD #(parameter LOC = "") (input wire PAD);
endmodule
module X_OPAD #(parameter LOC = "") (input wire PAD);
endmodule
module X_BPAD #(parameter LOC = "") (inout wire PAD);
endmodule
module X_PU #(parameter LOC = "") (output wire O);
  pullup (O);
endmodule
module X_OBUFT #(parameter LOC = "") (input wire I, CTL, output wire O);
  assign O = CTL ? 1'bz : I;
endmodule

// Registers. They start with INIT, as after loading a bitstream.
module X_FF #(
  parameter       LOC  = "", XON = "", MSGON = "",
  parameter logic INIT = 1'b0
) (
  input wire CLK, CE, I, RST, SET,
  output logic O = INIT
);
  always @(posedge CLK or posedge RST or posedge SET) begin
    if (RST) O <= 1'b0;
    else if (SET) O <= 1'b1;
    else if (CE) O <= I;
  end
endmodule
module X_SFF #(
  parameter       LOC  = "", XON = "", MSGON = "",
  parameter logic INIT = 1'b0
) (
  input wire CLK, CE, I, RST, SET, SRST, SSET,
  output logic O = INIT
);
  always @(posedge CLK or posedge RST or posedge SET) begin
    if (RST) O <= 1'b0;
    else if (SET) O <= 1'b1;
    else if (SRST) O <= 1'b0;
    else if (SSET) O <= 1'b1;
    else if (CE) O <= I;
  end
endmodule
module X_FDDRCPE #(
  parameter       LOC  = "",
  parameter logic INIT = 1'b0
) (
  input wire C0, C1, CE, CLR, D0, D1, PRE,
  output logic Q = INIT
);
  always @(posedge C0 or posedge C1) begin
    if (CE) Q <= C0 ? D0 : D1;  // C1 is the inverse of C0
  end
endmodule
module X_RAMD16 #(
  parameter              LOC  = "",
  parameter logic [15:0] INIT = '0
) (
  input wire CLK, WE, I, RADR0, RADR1, RADR2, RADR3, WADR0, WADR1, WADR2, WADR3,
  output wire O
);
  logic [15:0] mem = INIT;
  always @(posedge CLK) if (WE) mem[{WADR3, WADR2, WADR1, WADR0}] <= I;
  assign O = mem[{RADR3, RADR2, RADR1, RADR0}];
endmodule
module X_MULT18X18SIO #(
  parameter int AREG = 0, BREG = 0, PREG = 0,
  parameter     B_INPUT = "", LOC = ""
) (
  input  wire CEA, CEB, CEP, CLK, RSTA, RSTB, RSTP,
  input  wire signed [17:0] A, B, BCIN,
  output wire signed [17:0] BCOUT,
  output wire signed [35:0] P
);
  assign P     = A * B;
  assign BCOUT = B;
  initial if (AREG != 0 || BREG != 0 || PREG != 0) $fatal(1, "no model of the multiplier's registers");
endmodule

// Clocks. CLK0 and CLKDV change in one step, because data passes between them.
module X_BUFGMUX #(parameter LOC = "") (input wire I0, I1, S, output wire O);
  assign O = S ? I1 : I0;
endmodule
module X_DCM_SP #(
  parameter DUTY_CYCLE_CORRECTION = "", CLKOUT_PHASE_SHIFT = "", DESKEW_ADJUST = "", DFS_FREQUENCY_MODE = "",
  parameter STARTUP_WAIT = "", CLK_FEEDBACK = "", DLL_FREQUENCY_MODE = "", CLKIN_DIVIDE_BY_2 = "", LOC = "",
  parameter FACTORY_JF = 0, PHASE_SHIFT = 0, CLKDV_DIVIDE = 0.0, CLKIN_PERIOD = 0.0, CLKFX_DIVIDE = 0,
  parameter CLKFX_MULTIPLY = 0
) (
  input  wire        CLKIN, CLKFB, RST, DSSEN, PSINCDEC, PSEN, PSCLK,
  output logic       CLK0 = 1'b0, CLKDV = 1'b0, CLKFX = 1'b0, LOCKED = 1'b0,
  output wire        CLK90, CLK180, CLK270, CLK2X, CLK2X180, CLKFX180, PSDONE,
  output wire  [7:0] STATUS
);
  int unsigned count = 0;
  always @(CLKIN) begin
    CLK0 = CLKIN;
    if (CLKIN) begin
      count++;
      CLKDV  = count % 32'($rtoi(CLKDV_DIVIDE)) < 32'($rtoi(CLKDV_DIVIDE)) / 2;
      LOCKED = count > 1000;
    end
  end
  always #(CLKIN_PERIOD * CLKFX_DIVIDE / CLKFX_MULTIPLY / 2.0) CLKFX = ~CLKFX;
endmodule

// Block RAMs
module X_RAMB16_S4_S4 #(
  parameter logic [255:0] INIT_00 = '0,
  parameter logic [255:0] INIT_01 = '0,
  parameter logic [255:0] INIT_02 = '0,
  parameter logic [255:0] INIT_03 = '0,
  parameter logic [255:0] INIT_04 = '0,
  parameter logic [255:0] INIT_05 = '0,
  parameter logic [255:0] INIT_06 = '0,
  parameter logic [255:0] INIT_07 = '0,
  parameter logic [255:0] INIT_08 = '0,
  parameter logic [255:0] INIT_09 = '0,
  parameter logic [255:0] INIT_0A = '0,
  parameter logic [255:0] INIT_0B = '0,
  parameter logic [255:0] INIT_0C = '0,
  parameter logic [255:0] INIT_0D = '0,
  parameter logic [255:0] INIT_0E = '0,
  parameter logic [255:0] INIT_0F = '0,
  parameter logic [255:0] INIT_10 = '0,
  parameter logic [255:0] INIT_11 = '0,
  parameter logic [255:0] INIT_12 = '0,
  parameter logic [255:0] INIT_13 = '0,
  parameter logic [255:0] INIT_14 = '0,
  parameter logic [255:0] INIT_15 = '0,
  parameter logic [255:0] INIT_16 = '0,
  parameter logic [255:0] INIT_17 = '0,
  parameter logic [255:0] INIT_18 = '0,
  parameter logic [255:0] INIT_19 = '0,
  parameter logic [255:0] INIT_1A = '0,
  parameter logic [255:0] INIT_1B = '0,
  parameter logic [255:0] INIT_1C = '0,
  parameter logic [255:0] INIT_1D = '0,
  parameter logic [255:0] INIT_1E = '0,
  parameter logic [255:0] INIT_1F = '0,
  parameter logic [255:0] INIT_20 = '0,
  parameter logic [255:0] INIT_21 = '0,
  parameter logic [255:0] INIT_22 = '0,
  parameter logic [255:0] INIT_23 = '0,
  parameter logic [255:0] INIT_24 = '0,
  parameter logic [255:0] INIT_25 = '0,
  parameter logic [255:0] INIT_26 = '0,
  parameter logic [255:0] INIT_27 = '0,
  parameter logic [255:0] INIT_28 = '0,
  parameter logic [255:0] INIT_29 = '0,
  parameter logic [255:0] INIT_2A = '0,
  parameter logic [255:0] INIT_2B = '0,
  parameter logic [255:0] INIT_2C = '0,
  parameter logic [255:0] INIT_2D = '0,
  parameter logic [255:0] INIT_2E = '0,
  parameter logic [255:0] INIT_2F = '0,
  parameter logic [255:0] INIT_30 = '0,
  parameter logic [255:0] INIT_31 = '0,
  parameter logic [255:0] INIT_32 = '0,
  parameter logic [255:0] INIT_33 = '0,
  parameter logic [255:0] INIT_34 = '0,
  parameter logic [255:0] INIT_35 = '0,
  parameter logic [255:0] INIT_36 = '0,
  parameter logic [255:0] INIT_37 = '0,
  parameter logic [255:0] INIT_38 = '0,
  parameter logic [255:0] INIT_39 = '0,
  parameter logic [255:0] INIT_3A = '0,
  parameter logic [255:0] INIT_3B = '0,
  parameter logic [255:0] INIT_3C = '0,
  parameter logic [255:0] INIT_3D = '0,
  parameter logic [255:0] INIT_3E = '0,
  parameter logic [255:0] INIT_3F = '0,
  parameter logic [3:0] INIT_A = '0, INIT_B = '0, SRVAL_A = '0, SRVAL_B = '0,
  parameter WRITE_MODE_A = "", WRITE_MODE_B = "", LOC = "", SETUP_ALL = 0, SETUP_READ_FIRST = 0
) (
  input  logic CLKA, ENA, SSRA, WEA,
  input  logic [11:0] ADDRA,
  input  logic [3:0] DIA,
  output logic [3:0] DOA = '0,
  input  logic CLKB, ENB, SSRB, WEB,
  input  logic [11:0] ADDRB,
  input  logic [3:0] DIB,
  output logic [3:0] DOB = '0
);
  logic [3:0] mem [4096];
  initial begin
    logic [16383:0] all;
    all = {
      INIT_3F, INIT_3E, INIT_3D, INIT_3C, INIT_3B, INIT_3A, INIT_39, INIT_38, INIT_37, INIT_36, INIT_35,
      INIT_34, INIT_33, INIT_32, INIT_31, INIT_30, INIT_2F, INIT_2E, INIT_2D, INIT_2C, INIT_2B, INIT_2A,
      INIT_29, INIT_28, INIT_27, INIT_26, INIT_25, INIT_24, INIT_23, INIT_22, INIT_21, INIT_20, INIT_1F,
      INIT_1E, INIT_1D, INIT_1C, INIT_1B, INIT_1A, INIT_19, INIT_18, INIT_17, INIT_16, INIT_15, INIT_14,
      INIT_13, INIT_12, INIT_11, INIT_10, INIT_0F, INIT_0E, INIT_0D, INIT_0C, INIT_0B, INIT_0A, INIT_09,
      INIT_08, INIT_07, INIT_06, INIT_05, INIT_04, INIT_03, INIT_02, INIT_01, INIT_00
    };
    for (int i = 0; i < 4096; i++) mem[i] = all[4*i+:4];
  end
  always @(posedge CLKA) if (ENA) begin
    DOA <= SSRA ? SRVAL_A[3:0] : mem[ADDRA];
    if (WEA) mem[ADDRA] <= DIA;
  end
  always @(posedge CLKB) if (ENB) begin
    DOB <= SSRB ? SRVAL_B[3:0] : mem[ADDRB];
    if (WEB) mem[ADDRB] <= DIB;
  end
endmodule
module X_RAMB16_S9_S9 #(
  parameter logic [255:0] INIT_00 = '0,
  parameter logic [255:0] INIT_01 = '0,
  parameter logic [255:0] INIT_02 = '0,
  parameter logic [255:0] INIT_03 = '0,
  parameter logic [255:0] INIT_04 = '0,
  parameter logic [255:0] INIT_05 = '0,
  parameter logic [255:0] INIT_06 = '0,
  parameter logic [255:0] INIT_07 = '0,
  parameter logic [255:0] INIT_08 = '0,
  parameter logic [255:0] INIT_09 = '0,
  parameter logic [255:0] INIT_0A = '0,
  parameter logic [255:0] INIT_0B = '0,
  parameter logic [255:0] INIT_0C = '0,
  parameter logic [255:0] INIT_0D = '0,
  parameter logic [255:0] INIT_0E = '0,
  parameter logic [255:0] INIT_0F = '0,
  parameter logic [255:0] INIT_10 = '0,
  parameter logic [255:0] INIT_11 = '0,
  parameter logic [255:0] INIT_12 = '0,
  parameter logic [255:0] INIT_13 = '0,
  parameter logic [255:0] INIT_14 = '0,
  parameter logic [255:0] INIT_15 = '0,
  parameter logic [255:0] INIT_16 = '0,
  parameter logic [255:0] INIT_17 = '0,
  parameter logic [255:0] INIT_18 = '0,
  parameter logic [255:0] INIT_19 = '0,
  parameter logic [255:0] INIT_1A = '0,
  parameter logic [255:0] INIT_1B = '0,
  parameter logic [255:0] INIT_1C = '0,
  parameter logic [255:0] INIT_1D = '0,
  parameter logic [255:0] INIT_1E = '0,
  parameter logic [255:0] INIT_1F = '0,
  parameter logic [255:0] INIT_20 = '0,
  parameter logic [255:0] INIT_21 = '0,
  parameter logic [255:0] INIT_22 = '0,
  parameter logic [255:0] INIT_23 = '0,
  parameter logic [255:0] INIT_24 = '0,
  parameter logic [255:0] INIT_25 = '0,
  parameter logic [255:0] INIT_26 = '0,
  parameter logic [255:0] INIT_27 = '0,
  parameter logic [255:0] INIT_28 = '0,
  parameter logic [255:0] INIT_29 = '0,
  parameter logic [255:0] INIT_2A = '0,
  parameter logic [255:0] INIT_2B = '0,
  parameter logic [255:0] INIT_2C = '0,
  parameter logic [255:0] INIT_2D = '0,
  parameter logic [255:0] INIT_2E = '0,
  parameter logic [255:0] INIT_2F = '0,
  parameter logic [255:0] INIT_30 = '0,
  parameter logic [255:0] INIT_31 = '0,
  parameter logic [255:0] INIT_32 = '0,
  parameter logic [255:0] INIT_33 = '0,
  parameter logic [255:0] INIT_34 = '0,
  parameter logic [255:0] INIT_35 = '0,
  parameter logic [255:0] INIT_36 = '0,
  parameter logic [255:0] INIT_37 = '0,
  parameter logic [255:0] INIT_38 = '0,
  parameter logic [255:0] INIT_39 = '0,
  parameter logic [255:0] INIT_3A = '0,
  parameter logic [255:0] INIT_3B = '0,
  parameter logic [255:0] INIT_3C = '0,
  parameter logic [255:0] INIT_3D = '0,
  parameter logic [255:0] INIT_3E = '0,
  parameter logic [255:0] INIT_3F = '0,
  parameter logic [255:0] INITP_00 = '0,
  parameter logic [255:0] INITP_01 = '0,
  parameter logic [255:0] INITP_02 = '0,
  parameter logic [255:0] INITP_03 = '0,
  parameter logic [255:0] INITP_04 = '0,
  parameter logic [255:0] INITP_05 = '0,
  parameter logic [255:0] INITP_06 = '0,
  parameter logic [255:0] INITP_07 = '0,
  parameter logic [8:0] INIT_A = '0, INIT_B = '0, SRVAL_A = '0, SRVAL_B = '0,
  parameter WRITE_MODE_A = "", WRITE_MODE_B = "", LOC = "", SETUP_ALL = 0, SETUP_READ_FIRST = 0
) (
  input  logic CLKA, ENA, SSRA, WEA,
  input  logic [10:0] ADDRA,
  input  logic [7:0] DIA,
  output logic [7:0] DOA = '0,
  input  logic [0:0] DIPA,
  output logic [0:0] DOPA = '0,
  input  logic CLKB, ENB, SSRB, WEB,
  input  logic [10:0] ADDRB,
  input  logic [7:0] DIB,
  output logic [7:0] DOB = '0,
  input  logic [0:0] DIPB,
  output logic [0:0] DOPB = '0
);
  logic [7:0] mem [2048];
  logic [0:0] par [2048];
  initial begin
    logic [16383:0] all;
    all = {
      INIT_3F, INIT_3E, INIT_3D, INIT_3C, INIT_3B, INIT_3A, INIT_39, INIT_38, INIT_37, INIT_36, INIT_35,
      INIT_34, INIT_33, INIT_32, INIT_31, INIT_30, INIT_2F, INIT_2E, INIT_2D, INIT_2C, INIT_2B, INIT_2A,
      INIT_29, INIT_28, INIT_27, INIT_26, INIT_25, INIT_24, INIT_23, INIT_22, INIT_21, INIT_20, INIT_1F,
      INIT_1E, INIT_1D, INIT_1C, INIT_1B, INIT_1A, INIT_19, INIT_18, INIT_17, INIT_16, INIT_15, INIT_14,
      INIT_13, INIT_12, INIT_11, INIT_10, INIT_0F, INIT_0E, INIT_0D, INIT_0C, INIT_0B, INIT_0A, INIT_09,
      INIT_08, INIT_07, INIT_06, INIT_05, INIT_04, INIT_03, INIT_02, INIT_01, INIT_00
    };
    for (int i = 0; i < 2048; i++) mem[i] = all[8*i+:8];
    all = 16384'({INITP_07, INITP_06, INITP_05, INITP_04, INITP_03, INITP_02, INITP_01, INITP_00});
    for (int i = 0; i < 2048; i++) par[i] = all[1*i+:1];
  end
  always @(posedge CLKA) if (ENA) begin
    DOA <= SSRA ? SRVAL_A[7:0] : mem[ADDRA];
    if (WEA) mem[ADDRA] <= DIA;
    DOPA <= SSRA ? SRVAL_A[8:8] : par[ADDRA];
    if (WEA) par[ADDRA] <= DIPA;
  end
  always @(posedge CLKB) if (ENB) begin
    DOB <= SSRB ? SRVAL_B[7:0] : mem[ADDRB];
    if (WEB) mem[ADDRB] <= DIB;
    DOPB <= SSRB ? SRVAL_B[8:8] : par[ADDRB];
    if (WEB) par[ADDRB] <= DIPB;
  end
endmodule
module X_RAMB16_S18_S18 #(
  parameter logic [255:0] INIT_00 = '0,
  parameter logic [255:0] INIT_01 = '0,
  parameter logic [255:0] INIT_02 = '0,
  parameter logic [255:0] INIT_03 = '0,
  parameter logic [255:0] INIT_04 = '0,
  parameter logic [255:0] INIT_05 = '0,
  parameter logic [255:0] INIT_06 = '0,
  parameter logic [255:0] INIT_07 = '0,
  parameter logic [255:0] INIT_08 = '0,
  parameter logic [255:0] INIT_09 = '0,
  parameter logic [255:0] INIT_0A = '0,
  parameter logic [255:0] INIT_0B = '0,
  parameter logic [255:0] INIT_0C = '0,
  parameter logic [255:0] INIT_0D = '0,
  parameter logic [255:0] INIT_0E = '0,
  parameter logic [255:0] INIT_0F = '0,
  parameter logic [255:0] INIT_10 = '0,
  parameter logic [255:0] INIT_11 = '0,
  parameter logic [255:0] INIT_12 = '0,
  parameter logic [255:0] INIT_13 = '0,
  parameter logic [255:0] INIT_14 = '0,
  parameter logic [255:0] INIT_15 = '0,
  parameter logic [255:0] INIT_16 = '0,
  parameter logic [255:0] INIT_17 = '0,
  parameter logic [255:0] INIT_18 = '0,
  parameter logic [255:0] INIT_19 = '0,
  parameter logic [255:0] INIT_1A = '0,
  parameter logic [255:0] INIT_1B = '0,
  parameter logic [255:0] INIT_1C = '0,
  parameter logic [255:0] INIT_1D = '0,
  parameter logic [255:0] INIT_1E = '0,
  parameter logic [255:0] INIT_1F = '0,
  parameter logic [255:0] INIT_20 = '0,
  parameter logic [255:0] INIT_21 = '0,
  parameter logic [255:0] INIT_22 = '0,
  parameter logic [255:0] INIT_23 = '0,
  parameter logic [255:0] INIT_24 = '0,
  parameter logic [255:0] INIT_25 = '0,
  parameter logic [255:0] INIT_26 = '0,
  parameter logic [255:0] INIT_27 = '0,
  parameter logic [255:0] INIT_28 = '0,
  parameter logic [255:0] INIT_29 = '0,
  parameter logic [255:0] INIT_2A = '0,
  parameter logic [255:0] INIT_2B = '0,
  parameter logic [255:0] INIT_2C = '0,
  parameter logic [255:0] INIT_2D = '0,
  parameter logic [255:0] INIT_2E = '0,
  parameter logic [255:0] INIT_2F = '0,
  parameter logic [255:0] INIT_30 = '0,
  parameter logic [255:0] INIT_31 = '0,
  parameter logic [255:0] INIT_32 = '0,
  parameter logic [255:0] INIT_33 = '0,
  parameter logic [255:0] INIT_34 = '0,
  parameter logic [255:0] INIT_35 = '0,
  parameter logic [255:0] INIT_36 = '0,
  parameter logic [255:0] INIT_37 = '0,
  parameter logic [255:0] INIT_38 = '0,
  parameter logic [255:0] INIT_39 = '0,
  parameter logic [255:0] INIT_3A = '0,
  parameter logic [255:0] INIT_3B = '0,
  parameter logic [255:0] INIT_3C = '0,
  parameter logic [255:0] INIT_3D = '0,
  parameter logic [255:0] INIT_3E = '0,
  parameter logic [255:0] INIT_3F = '0,
  parameter logic [255:0] INITP_00 = '0,
  parameter logic [255:0] INITP_01 = '0,
  parameter logic [255:0] INITP_02 = '0,
  parameter logic [255:0] INITP_03 = '0,
  parameter logic [255:0] INITP_04 = '0,
  parameter logic [255:0] INITP_05 = '0,
  parameter logic [255:0] INITP_06 = '0,
  parameter logic [255:0] INITP_07 = '0,
  parameter logic [17:0] INIT_A = '0, INIT_B = '0, SRVAL_A = '0, SRVAL_B = '0,
  parameter WRITE_MODE_A = "", WRITE_MODE_B = "", LOC = "", SETUP_ALL = 0, SETUP_READ_FIRST = 0
) (
  input  logic CLKA, ENA, SSRA, WEA,
  input  logic [9:0] ADDRA,
  input  logic [15:0] DIA,
  output logic [15:0] DOA = '0,
  input  logic [1:0] DIPA,
  output logic [1:0] DOPA = '0,
  input  logic CLKB, ENB, SSRB, WEB,
  input  logic [9:0] ADDRB,
  input  logic [15:0] DIB,
  output logic [15:0] DOB = '0,
  input  logic [1:0] DIPB,
  output logic [1:0] DOPB = '0
);
  logic [15:0] mem [1024];
  logic [1:0] par [1024];
  initial begin
    logic [16383:0] all;
    all = {
      INIT_3F, INIT_3E, INIT_3D, INIT_3C, INIT_3B, INIT_3A, INIT_39, INIT_38, INIT_37, INIT_36, INIT_35,
      INIT_34, INIT_33, INIT_32, INIT_31, INIT_30, INIT_2F, INIT_2E, INIT_2D, INIT_2C, INIT_2B, INIT_2A,
      INIT_29, INIT_28, INIT_27, INIT_26, INIT_25, INIT_24, INIT_23, INIT_22, INIT_21, INIT_20, INIT_1F,
      INIT_1E, INIT_1D, INIT_1C, INIT_1B, INIT_1A, INIT_19, INIT_18, INIT_17, INIT_16, INIT_15, INIT_14,
      INIT_13, INIT_12, INIT_11, INIT_10, INIT_0F, INIT_0E, INIT_0D, INIT_0C, INIT_0B, INIT_0A, INIT_09,
      INIT_08, INIT_07, INIT_06, INIT_05, INIT_04, INIT_03, INIT_02, INIT_01, INIT_00
    };
    for (int i = 0; i < 1024; i++) mem[i] = all[16*i+:16];
    all = 16384'({INITP_07, INITP_06, INITP_05, INITP_04, INITP_03, INITP_02, INITP_01, INITP_00});
    for (int i = 0; i < 1024; i++) par[i] = all[2*i+:2];
  end
  always @(posedge CLKA) if (ENA) begin
    DOA <= SSRA ? SRVAL_A[15:0] : mem[ADDRA];
    if (WEA) mem[ADDRA] <= DIA;
    DOPA <= SSRA ? SRVAL_A[17:16] : par[ADDRA];
    if (WEA) par[ADDRA] <= DIPA;
  end
  always @(posedge CLKB) if (ENB) begin
    DOB <= SSRB ? SRVAL_B[15:0] : mem[ADDRB];
    if (WEB) mem[ADDRB] <= DIB;
    DOPB <= SSRB ? SRVAL_B[17:16] : par[ADDRB];
    if (WEB) par[ADDRB] <= DIPB;
  end
endmodule
module X_RAMB16_S36_S36 #(
  parameter logic [255:0] INIT_00 = '0,
  parameter logic [255:0] INIT_01 = '0,
  parameter logic [255:0] INIT_02 = '0,
  parameter logic [255:0] INIT_03 = '0,
  parameter logic [255:0] INIT_04 = '0,
  parameter logic [255:0] INIT_05 = '0,
  parameter logic [255:0] INIT_06 = '0,
  parameter logic [255:0] INIT_07 = '0,
  parameter logic [255:0] INIT_08 = '0,
  parameter logic [255:0] INIT_09 = '0,
  parameter logic [255:0] INIT_0A = '0,
  parameter logic [255:0] INIT_0B = '0,
  parameter logic [255:0] INIT_0C = '0,
  parameter logic [255:0] INIT_0D = '0,
  parameter logic [255:0] INIT_0E = '0,
  parameter logic [255:0] INIT_0F = '0,
  parameter logic [255:0] INIT_10 = '0,
  parameter logic [255:0] INIT_11 = '0,
  parameter logic [255:0] INIT_12 = '0,
  parameter logic [255:0] INIT_13 = '0,
  parameter logic [255:0] INIT_14 = '0,
  parameter logic [255:0] INIT_15 = '0,
  parameter logic [255:0] INIT_16 = '0,
  parameter logic [255:0] INIT_17 = '0,
  parameter logic [255:0] INIT_18 = '0,
  parameter logic [255:0] INIT_19 = '0,
  parameter logic [255:0] INIT_1A = '0,
  parameter logic [255:0] INIT_1B = '0,
  parameter logic [255:0] INIT_1C = '0,
  parameter logic [255:0] INIT_1D = '0,
  parameter logic [255:0] INIT_1E = '0,
  parameter logic [255:0] INIT_1F = '0,
  parameter logic [255:0] INIT_20 = '0,
  parameter logic [255:0] INIT_21 = '0,
  parameter logic [255:0] INIT_22 = '0,
  parameter logic [255:0] INIT_23 = '0,
  parameter logic [255:0] INIT_24 = '0,
  parameter logic [255:0] INIT_25 = '0,
  parameter logic [255:0] INIT_26 = '0,
  parameter logic [255:0] INIT_27 = '0,
  parameter logic [255:0] INIT_28 = '0,
  parameter logic [255:0] INIT_29 = '0,
  parameter logic [255:0] INIT_2A = '0,
  parameter logic [255:0] INIT_2B = '0,
  parameter logic [255:0] INIT_2C = '0,
  parameter logic [255:0] INIT_2D = '0,
  parameter logic [255:0] INIT_2E = '0,
  parameter logic [255:0] INIT_2F = '0,
  parameter logic [255:0] INIT_30 = '0,
  parameter logic [255:0] INIT_31 = '0,
  parameter logic [255:0] INIT_32 = '0,
  parameter logic [255:0] INIT_33 = '0,
  parameter logic [255:0] INIT_34 = '0,
  parameter logic [255:0] INIT_35 = '0,
  parameter logic [255:0] INIT_36 = '0,
  parameter logic [255:0] INIT_37 = '0,
  parameter logic [255:0] INIT_38 = '0,
  parameter logic [255:0] INIT_39 = '0,
  parameter logic [255:0] INIT_3A = '0,
  parameter logic [255:0] INIT_3B = '0,
  parameter logic [255:0] INIT_3C = '0,
  parameter logic [255:0] INIT_3D = '0,
  parameter logic [255:0] INIT_3E = '0,
  parameter logic [255:0] INIT_3F = '0,
  parameter logic [255:0] INITP_00 = '0,
  parameter logic [255:0] INITP_01 = '0,
  parameter logic [255:0] INITP_02 = '0,
  parameter logic [255:0] INITP_03 = '0,
  parameter logic [255:0] INITP_04 = '0,
  parameter logic [255:0] INITP_05 = '0,
  parameter logic [255:0] INITP_06 = '0,
  parameter logic [255:0] INITP_07 = '0,
  parameter logic [35:0] INIT_A = '0, INIT_B = '0, SRVAL_A = '0, SRVAL_B = '0,
  parameter WRITE_MODE_A = "", WRITE_MODE_B = "", LOC = "", SETUP_ALL = 0, SETUP_READ_FIRST = 0
) (
  input  logic CLKA, ENA, SSRA, WEA,
  input  logic [8:0] ADDRA,
  input  logic [31:0] DIA,
  output logic [31:0] DOA = '0,
  input  logic [3:0] DIPA,
  output logic [3:0] DOPA = '0,
  input  logic CLKB, ENB, SSRB, WEB,
  input  logic [8:0] ADDRB,
  input  logic [31:0] DIB,
  output logic [31:0] DOB = '0,
  input  logic [3:0] DIPB,
  output logic [3:0] DOPB = '0
);
  logic [31:0] mem [512];
  logic [3:0] par [512];
  initial begin
    logic [16383:0] all;
    all = {
      INIT_3F, INIT_3E, INIT_3D, INIT_3C, INIT_3B, INIT_3A, INIT_39, INIT_38, INIT_37, INIT_36, INIT_35,
      INIT_34, INIT_33, INIT_32, INIT_31, INIT_30, INIT_2F, INIT_2E, INIT_2D, INIT_2C, INIT_2B, INIT_2A,
      INIT_29, INIT_28, INIT_27, INIT_26, INIT_25, INIT_24, INIT_23, INIT_22, INIT_21, INIT_20, INIT_1F,
      INIT_1E, INIT_1D, INIT_1C, INIT_1B, INIT_1A, INIT_19, INIT_18, INIT_17, INIT_16, INIT_15, INIT_14,
      INIT_13, INIT_12, INIT_11, INIT_10, INIT_0F, INIT_0E, INIT_0D, INIT_0C, INIT_0B, INIT_0A, INIT_09,
      INIT_08, INIT_07, INIT_06, INIT_05, INIT_04, INIT_03, INIT_02, INIT_01, INIT_00
    };
    for (int i = 0; i < 512; i++) mem[i] = all[32*i+:32];
    all = 16384'({INITP_07, INITP_06, INITP_05, INITP_04, INITP_03, INITP_02, INITP_01, INITP_00});
    for (int i = 0; i < 512; i++) par[i] = all[4*i+:4];
  end
  always @(posedge CLKA) if (ENA) begin
    DOA <= SSRA ? SRVAL_A[31:0] : mem[ADDRA];
    if (WEA) mem[ADDRA] <= DIA;
    DOPA <= SSRA ? SRVAL_A[35:32] : par[ADDRA];
    if (WEA) par[ADDRA] <= DIPA;
  end
  always @(posedge CLKB) if (ENB) begin
    DOB <= SSRB ? SRVAL_B[31:0] : mem[ADDRB];
    if (WEB) mem[ADDRB] <= DIB;
    DOPB <= SSRB ? SRVAL_B[35:32] : par[ADDRB];
    if (WEB) par[ADDRB] <= DIPB;
  end
endmodule
