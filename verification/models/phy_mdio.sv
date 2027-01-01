// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The management interface of the KSZ8721BL Ethernet PHY (IEEE 802.3 clause 22), with only the
// registers that software needs to find the PHY and its link.
//
// It can start isolated from the MII, as the real chip does if its ISO pin is high at reset. The link
// then comes up only after software has cleared that.
//
// +phy_address=<n> changes the address. 32 or more makes it silent, with the link up.

module phy_mdio #(
  parameter logic StartIsolated = 1'b1
) (
  input  logic mdc_i,
  input  logic mdio_i,      // the level on the pin
  output logic mdio_oe_o,
  output logic mdio_o,
  input  logic cable_i,
  output logic link_o       // the link is up and frames pass
);

  int unsigned address;
  int unsigned ones;        // length of the preamble so far
  int unsigned bits;        // bits received in this frame, or 0 between frames
  logic [31:0] frame;
  logic [15:0] control, advertise, read_data;
  logic        addressed, reading;
  logic        was_down;    // the link bit stays 0 until it is read once

  initial begin
    if (!$value$plusargs("phy_address=%d", address)) address = 1;
    ones      = 0;
    bits      = 0;
    control   = (StartIsolated && address < 32) ? 16'h3500 : 16'h3100;
    advertise = 16'h01E1;
    addressed = 1'b0;
    reading   = 1'b0;
    mdio_oe_o = 1'b0;
    mdio_o    = 1'b1;
  end

  assign link_o = cable_i & (control[11:10] == '0);

  logic clear_was_down = 1'b0;
  always @(negedge link_o or posedge clear_was_down) was_down = ~link_o;

  always @(posedge mdc_i) begin
    clear_was_down = 1'b0;
    if (bits == 0) begin
      // A frame starts with a 0 after at least 32 ones.
      if (!mdio_i && ones >= 32) begin
        bits      = 1;
        addressed = 1'b0;
        reading   = 1'b0;
      end
      ones  = mdio_i ? ones + 1 : 0;
      frame = '0;
    end else begin
      frame = {frame[30:0], mdio_i};
      bits  = bits + 1;
      // 01, operation, PHY address, register
      if (bits == 14) begin
        addressed = frame[12] && (32'(frame[9:5]) == address);
        reading   = (frame[11:10] == 2'b10);
        unique case (frame[4:0])
          5'd0:    read_data = control;
          5'd1:    read_data = {13'h0F0D, link_o & ~was_down, 2'b01};
          5'd2:    read_data = 16'h0022;
          5'd3:    read_data = 16'h1619;
          5'd4:    read_data = advertise;
          5'd5:    read_data = 16'h45E1;    // the other side can do everything
          default: read_data = 16'h0000;
        endcase
        if (addressed && reading && frame[4:0] == 5'd1) clear_was_down = 1'b1;
      end
      // The second turnaround bit is 0, then the data follows.
      if (addressed && reading) begin
        mdio_oe_o = (bits >= 15 && bits < 32);
        mdio_o    = (bits >= 16 && bits < 32) ? read_data[31 - bits] : 1'b0;
      end
      if (bits == 32) begin
        if (addressed && !reading && frame[22:18] == 5'd0) begin
          control = {frame[15:10], 1'b0, frame[8:0]};
        end
        if (addressed && !reading && frame[22:18] == 5'd4) advertise = frame[15:0];
        bits = 0;
      end
    end
  end

endmodule
