// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Ethernet receiver, entirely in the PHY's receive clock domain.
//
// It finds the start of a frame, checks its destination address, length and CRC, and writes it to
// one of two buffers. A finished frame is announced with a pulse. A frame that arrives while both
// buffers are full is counted as dropped.

module eth_rx #(
  parameter int unsigned BufWords  = 512,
  localparam int unsigned WordWidth = $clog2(BufWords)
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  pano_g1_pkg::mii_rx_t mii_i,

  // These must be stable while frames arrive.
  input  logic                 enable_i,
  input  logic                 promiscuous_i,
  input  logic [47:0]          mac_i,

  // Buffers. A pulse on done_o hands buffer done_idx_o to the reader.
  input  logic [1:0]           full_i,
  output logic                 done_o,
  output logic                 done_idx_o,
  output logic [10:0]          done_len_o,  // without the check sequence
  output logic                 bad_o,       // pulse: damaged frame
  output logic                 drop_o,      // pulse: good frame, but no free buffer

  output logic                 ram_we_o,
  output logic [WordWidth:0]   ram_addr_o,
  output logic [31:0]          ram_wdata_o
);

  localparam logic [10:0] MinBytes = 11'(eth_pkg::MinFrame + eth_pkg::FcsBytes);
  localparam logic [10:0] MaxBytes = 11'(eth_pkg::MaxFrame + eth_pkg::FcsBytes);

  typedef enum logic [1:0] {
    StIdle,
    StPreamble,
    StData,
    StSkip       // ignore the rest of a frame
  } state_e;

  state_e      state_q, state_d;
  logic        start, finish, byte_valid;
  logic        nibble_q;            // the low half of a byte has arrived
  logic [3:0]  low_q;
  logic [7:0]  rx_byte;
  logic [10:0] count_q;             // bytes received, saturating
  logic [31:0] crc_q, crc_d;
  logic        crc_ok_q, error_q;
  logic        unicast_q, broadcast_q;
  logic        store_q;             // a buffer was free when the frame started
  logic        buf_q;
  logic [31:0] word_q;
  logic [10:0] pos;                 // byte position in the buffer
  logic [7:0]  mac_byte;

  assign start      = (state_q == StPreamble) & mii_i.dv & (mii_i.d == 4'hD);
  assign finish     = (state_q == StData) & ~mii_i.dv;
  assign byte_valid = (state_q == StData) & mii_i.dv & nibble_q;
  assign rx_byte    = {mii_i.d, low_q};
  assign crc_d      = eth_pkg::crc_next(crc_q, mii_i.d);

  always_comb begin
    state_d = state_q;
    unique case (state_q)
      StIdle: begin
        if (mii_i.dv) begin
          state_d = enable_i ? StPreamble : StSkip;
        end
      end
      StPreamble: begin
        if (!mii_i.dv) begin
          state_d = StIdle;
        end else if (mii_i.d == 4'hD) begin
          state_d = StData;
        end else if (mii_i.d != 4'h5) begin
          state_d = StSkip;
        end
      end
      default: begin
        if (!mii_i.dv) begin
          state_d = StIdle;
        end
      end
    endcase
  end

  // The first six bytes are the destination, most significant byte first.
  always_comb begin
    unique case (count_q[2:0])
      3'd0:    mac_byte = mac_i[47:40];
      3'd1:    mac_byte = mac_i[39:32];
      3'd2:    mac_byte = mac_i[31:24];
      3'd3:    mac_byte = mac_i[23:16];
      3'd4:    mac_byte = mac_i[15:8];
      default: mac_byte = mac_i[7:0];
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= StIdle;
      nibble_q    <= 1'b0;
      low_q       <= '0;
      count_q     <= '0;
      crc_q       <= '1;
      crc_ok_q    <= 1'b0;
      error_q     <= 1'b0;
      unicast_q   <= 1'b0;
      broadcast_q <= 1'b0;
      store_q     <= 1'b0;
    end else begin
      state_q <= state_d;
      if (start) begin
        nibble_q    <= 1'b0;
        count_q     <= '0;
        crc_q       <= '1;
        crc_ok_q    <= 1'b0;
        error_q     <= 1'b0;
        unicast_q   <= 1'b1;
        broadcast_q <= 1'b1;
        store_q     <= ~full_i[buf_q];
      end else if (state_q == StData && mii_i.dv) begin
        nibble_q <= ~nibble_q;
        low_q    <= mii_i.d;
        crc_q    <= crc_d;
        error_q  <= error_q | mii_i.er;
        if (nibble_q) begin
          crc_ok_q <= (crc_d == eth_pkg::CrcResidue);
          if (count_q != '1) begin
            count_q <= count_q + 11'd1;
          end
          if (count_q < 11'd6) begin
            unicast_q   <= unicast_q & (rx_byte == mac_byte);
            broadcast_q <= broadcast_q & (rx_byte == 8'hFF);
          end
        end
      end
    end
  end

  // A stray half byte at the end is allowed, because the CRC covers whole bytes only.
  logic good, wanted;
  assign good   = crc_ok_q & ~error_q & (count_q >= MinBytes) & (count_q <= MaxBytes);
  assign wanted = unicast_q | broadcast_q | promiscuous_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      buf_q      <= 1'b0;
      done_o     <= 1'b0;
      done_idx_o <= 1'b0;
      done_len_o <= '0;
      bad_o      <= 1'b0;
      drop_o     <= 1'b0;
    end else begin
      done_o <= finish & good & wanted & store_q;
      drop_o <= finish & good & wanted & ~store_q;
      bad_o  <= finish & ~good;
      if (finish && good && wanted && store_q) begin
        buf_q      <= ~buf_q;
        done_idx_o <= buf_q;
        done_len_o <= count_q - 11'(eth_pkg::FcsBytes);
      end
    end
  end

  // Bytes collect into words. Each byte also writes the word so far, so nothing is left over at the
  // end of a frame.
  assign pos = count_q + 11'(eth_pkg::FrameOffset);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      word_q      <= '0;
      ram_we_o    <= 1'b0;
      ram_addr_o  <= '0;
    end else begin
      ram_we_o <= byte_valid & store_q & (count_q < MaxBytes);
      if (byte_valid) begin
        word_q[8*pos[1:0]+:8] <= rx_byte;
        ram_addr_o            <= {buf_q, pos[2+:WordWidth]};
      end
    end
  end

  assign ram_wdata_o = word_q;

endmodule
