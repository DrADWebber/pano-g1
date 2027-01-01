// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Clock generator for Spartan-3E. One DCM makes both clocks from the 100 MHz oscillator:
// CLKDV = 100 / 4 = 25 MHz and CLKFX = 100 * 6 / 25 = 24 MHz.

module prim_clk_gen (
  input  logic clk_100_i,
  output logic clk_100_o,  // in phase with clk_25_o
  output logic clk_25_o,
  output logic clk_24_o,
  output logic locked_o
);

  logic clk_in, clk_fb_raw, clk_fb, clk_25_raw, clk_24_raw;

  IBUFG u_ibufg (
    .I(clk_100_i),
    .O(clk_in)
  );

  DCM_SP #(
    .CLKIN_PERIOD      (10.0),
    .CLKIN_DIVIDE_BY_2 ("FALSE"),
    .CLK_FEEDBACK      ("1X"),
    .CLKDV_DIVIDE      (4.0),
    .CLKFX_MULTIPLY    (6),
    .CLKFX_DIVIDE      (25),
    .CLKOUT_PHASE_SHIFT("NONE"),
    .DESKEW_ADJUST     ("SYSTEM_SYNCHRONOUS"),
    .STARTUP_WAIT      ("FALSE")
  ) u_dcm (
    .CLKIN   (clk_in),
    .CLKFB   (clk_fb),
    .RST     (1'b0),
    .DSSEN   (1'b0),
    .PSCLK   (1'b0),
    .PSEN    (1'b0),
    .PSINCDEC(1'b0),
    .CLK0    (clk_fb_raw),
    .CLK90   (),
    .CLK180  (),
    .CLK270  (),
    .CLK2X   (),
    .CLK2X180(),
    .CLKDV   (clk_25_raw),
    .CLKFX   (clk_24_raw),
    .CLKFX180(),
    .LOCKED  (locked_o),
    .PSDONE  (),
    .STATUS  ()
  );

  BUFG u_bufg_fb (
    .I(clk_fb_raw),
    .O(clk_fb)
  );

  assign clk_100_o = clk_fb;

  BUFG u_bufg_25 (
    .I(clk_25_raw),
    .O(clk_25_o)
  );

  BUFG u_bufg_24 (
    .I(clk_24_raw),
    .O(clk_24_o)
  );

endmodule
