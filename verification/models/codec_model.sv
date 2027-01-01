// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The parts of a WM8750 codec that we use: its registers behind the two-wire control port, and the I2S input. The clock
// must be several times faster than all its pins.
//
// It only looks at levels and their order. An assertion checks the times of the control port in our clocks of 40 ns.

module codec_model (
  input  logic               clk_i,
  input  logic               mclk_i,
  input  logic               bclk_i,
  input  logic               lrc_i,
  input  logic               data_i,
  input  logic               scl_i,
  input  logic               sda_i,
  output logic               sda_oe_o,       // it pulls SDA low

  output logic               valid_o,        // a new sample, after its right half
  output logic signed [15:0] left_o,
  output logic signed [15:0] right_o,
  output logic               on_o,           // its registers let the sound out, to the headphones and the speaker
  output int unsigned        writes_o,       // registers written
  output int unsigned        frame_o         // master clocks between the last two samples
);

  /////////////
  // Control //
  /////////////

  logic [8:0]  regs [64];
  logic        scl_q = 1'b1, sda_q = 1'b1, busy = 1'b0;
  int unsigned bits = 0, low = 0, high = 0;
  logic [23:0] shift;

  task automatic defaults();
    for (int i = 0; i < 64; i++) regs[i] = '0;
    regs[2]  = 9'h079;
    regs[3]  = 9'h079;
    regs[5]  = 9'h008;
    regs[7]  = 9'h00A;
    regs[10] = 9'h0FF;
    regs[11] = 9'h0FF;
    regs[34] = 9'h050;
    regs[35] = 9'h050;
    regs[36] = 9'h050;
    regs[37] = 9'h050;
    regs[40] = 9'h079;
    regs[41] = 9'h079;
  endtask

  initial begin
    defaults();
    writes_o = 0;
    sda_oe_o = 1'b0;
  end

  // 9 bits for each of three bytes: the address, the register with the highest bit of its value, and the rest
  always @(posedge clk_i) begin
    scl_q <= scl_i;
    sda_q <= sda_i;
    low   <= scl_i ? 0 : low + 1;
    high  <= scl_i ? high + 1 : 0;
    if (scl_i && scl_q && sda_q && !sda_i) begin
      busy     <= 1'b1;
      bits     <= 0;
      sda_oe_o <= 1'b0;
    end else if (scl_i && scl_q && !sda_q && sda_i) begin
      // The clock also rises once for the stop itself.
      if (busy && bits == 28) begin
        writes_o <= writes_o + 1;
        if (shift[15:9] == 7'd15) defaults();
        else regs[shift[14:9]] <= shift[8:0];
      end
      busy <= 1'b0;
    end else if (busy && scl_i && !scl_q) begin
      if (bits < 27 && bits % 9 != 8) shift <= {shift[22:0], sda_i};
      bits <= bits + 1;
      if (low < 33) $error("the control port's clock was low for less than 1.3 us");
    end else if (busy && !scl_i && scl_q) begin
      if (high < 15 && bits != 0) $error("the control port's clock was high for less than 0.6 us");
      sda_oe_o <= 1'b0;
      if (bits % 9 == 8) begin
        if (bits == 8 && shift[7:0] != 8'h34) busy <= 1'b0;
        else sda_oe_o <= 1'b1;
      end
    end
  end

  // 256 clocks a sample, I2S with 16 bits, both DACs to both pairs of outputs, and the speaker's right side inverted
  assign on_o = (regs[25][8:6] == 3'b011) & (regs[26][8:3] == '1) & ~regs[5][3] & (regs[7] == 9'h002) &
                (regs[8] == '0) & regs[34][8] & regs[37][8] & regs[24][4];

  ///////////
  // Sound //
  ///////////

  logic        bclk_q = 1'b0, lrc_q = 1'b0, mclk_q = 1'b0;
  int unsigned bit_no = 0, clocks = 0;
  logic [15:0] word;

  initial begin
    valid_o = 1'b0;
    left_o  = '0;
    right_o = '0;
    frame_o = 0;
  end

  always @(posedge clk_i) begin
    bclk_q  <= bclk_i;
    mclk_q  <= mclk_i;
    valid_o <= 1'b0;
    if (mclk_i && !mclk_q) clocks <= clocks + 1;
    if (bclk_i && !bclk_q) begin
      lrc_q  <= lrc_i;
      bit_no <= (lrc_i != lrc_q) ? 1 : bit_no + 1;
      if (lrc_i == lrc_q && bit_no >= 1 && bit_no <= 16) begin
        word <= {word[14:0], data_i};
        if (bit_no == 16) begin
          if (!lrc_i) begin
            left_o <= {word[14:0], data_i};
          end else begin
            right_o <= {word[14:0], data_i};
            valid_o <= 1'b1;
            frame_o <= clocks;
            clocks  <= 0;
          end
        end
      end
    end
  end

endmodule
