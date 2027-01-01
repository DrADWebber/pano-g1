// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Ethernet transmitter, entirely in the PHY's transmit clock domain. Full duplex only.
//
// A pulse on start_i sends one frame from the buffer. The transmitter adds the preamble, pads short
// frames and appends the check sequence. done_o pulses after the gap that must follow each frame.

module eth_tx #(
  parameter int unsigned BufWords  = 512,
  localparam int unsigned WordWidth = $clog2(BufWords)
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  output pano_g1_pkg::mii_tx_t mii_o,

  input  logic                 start_i,
  input  logic [10:0]          len_i,    // without padding or check sequence; stable until done_o
  output logic                 done_o,

  output logic [WordWidth-1:0] ram_addr_o,
  input  logic [31:0]          ram_rdata_i
);

  localparam logic [11:0] PreambleNibbles = 12'd16;
  localparam logic [11:0] FcsNibbles      = 12'(2 * eth_pkg::FcsBytes);
  localparam logic [11:0] GapNibbles      = 12'd24;
  localparam logic [11:0] MinNibbles      = 12'(2 * eth_pkg::MinFrame);

  typedef enum logic [2:0] {
    StIdle,
    StPreamble,
    StData,
    StFcs,
    StGap
  } state_e;

  state_e               state_q, state_d;
  logic [11:0]          cnt_q, cnt_d;  // nibbles sent in this state
  logic [11:0]          len_nibbles, data_nibbles;
  logic [31:0]          crc_q, crc_d;
  logic [3:0]           data_nibble;
  logic [11:0]          pos, pos_next; // nibble positions in the buffer
  pano_g1_pkg::mii_tx_t mii_d;

  assign len_nibbles  = {len_i, 1'b0};
  assign data_nibbles = (len_nibbles < MinNibbles) ? MinNibbles : len_nibbles;
  assign pos          = cnt_q + 12'(2 * eth_pkg::FrameOffset);
  assign data_nibble  = (cnt_q < len_nibbles) ? ram_rdata_i[4*pos[2:0]+:4] : 4'h0;

  always_comb begin
    state_d = state_q;
    cnt_d   = cnt_q + 12'd1;
    crc_d   = crc_q;
    mii_d   = '0;
    done_o  = 1'b0;

    unique case (state_q)
      StIdle: begin
        cnt_d = '0;
        if (start_i) begin
          state_d = StPreamble;
        end
      end
      StPreamble: begin
        mii_d.en = 1'b1;
        mii_d.d  = 4'h5;
        crc_d    = '1;
        if (cnt_q == PreambleNibbles - 12'd1) begin
          mii_d.d = 4'hD;
          state_d = StData;
          cnt_d   = '0;
        end
      end
      StData: begin
        mii_d.en = 1'b1;
        mii_d.d  = data_nibble;
        crc_d    = eth_pkg::crc_next(crc_q, data_nibble);
        if (cnt_q == data_nibbles - 12'd1) begin
          state_d = StFcs;
          cnt_d   = '0;
        end
      end
      StFcs: begin
        mii_d.en = 1'b1;
        mii_d.d  = ~crc_q[3:0];
        crc_d    = {4'h0, crc_q[31:4]};
        if (cnt_q == FcsNibbles - 12'd1) begin
          state_d = StGap;
          cnt_d   = '0;
        end
      end
      default: begin
        if (cnt_q == GapNibbles - 12'd1) begin
          state_d = StIdle;
          done_o  = 1'b1;
        end
      end
    endcase
  end

  // The RAM answers one clock later, so ask for the word that the next nibble needs.
  assign pos_next   = ((state_d == StData) ? cnt_d : 12'd0) + 12'(2 * eth_pkg::FrameOffset);
  assign ram_addr_o = pos_next[3+:WordWidth];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StIdle;
      cnt_q   <= '0;
      crc_q   <= '1;
      mii_o   <= '0;
    end else begin
      state_q <= state_d;
      cnt_q   <= cnt_d;
      crc_q   <= crc_d;
      mii_o   <= mii_d;
    end
  end

  logic unused_pos;
  assign unused_pos = ^{pos[11:3], pos_next[2:0]};

endmodule
