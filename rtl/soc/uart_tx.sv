// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// UART transmitter. tick_i pulses 16 times per bit.

module uart_tx (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  logic       tick_i,

  input  logic [1:0] data_bits_i,  // 0 to 3 for 5 to 8 bits
  input  logic       two_stop_i,
  input  logic       parity_en_i,
  input  logic       parity_even_i,
  input  logic       parity_stick_i,

  input  logic       valid_i,
  input  logic [7:0] data_i,
  output logic       ready_o,      // the byte is taken when valid_i and ready_o are both high
  output logic       busy_o,
  output logic       tx_o
);

  // The frame is sent from bit 0 up: start, data, optional parity, and stop bits as the ones that
  // are shifted in.
  logic [9:0] shift_q, shift_d;
  logic [3:0] bits_q, bits_d;  // bits left to send, including the current one
  logic [3:0] tick_cnt_q, tick_cnt_d;
  logic [7:0] data_masked;
  logic [9:0] frame;
  logic       parity;
  logic [3:0] data_len;

  assign data_len    = 4'd5 + 4'(data_bits_i);
  assign data_masked = data_i & (8'hFF >> (2'd3 - data_bits_i));
  assign parity      = parity_stick_i ? ~parity_even_i : (^data_masked ^ ~parity_even_i);

  always_comb begin
    // Ones above the data act as stop bits. Parity replaces the first of them.
    frame = {1'b1, data_i | ~(8'hFF >> (2'd3 - data_bits_i)), 1'b0};
    if (parity_en_i) begin
      frame[data_len + 4'd1] = parity;
    end
  end

  always_comb begin
    shift_d    = shift_q;
    bits_d     = bits_q;
    tick_cnt_d = tick_cnt_q;
    if (bits_q == '0) begin
      if (valid_i) begin
        shift_d    = frame;
        bits_d     = data_len + 4'd2 + 4'(parity_en_i) + 4'(two_stop_i);
        tick_cnt_d = '0;
      end
    end else if (tick_i) begin
      tick_cnt_d = tick_cnt_q + 4'd1;
      if (tick_cnt_q == 4'd15) begin
        shift_d = {1'b1, shift_q[9:1]};
        bits_d  = bits_q - 4'd1;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shift_q    <= '1;
      bits_q     <= '0;
      tick_cnt_q <= '0;
    end else begin
      shift_q    <= shift_d;
      bits_q     <= bits_d;
      tick_cnt_q <= tick_cnt_d;
    end
  end

  assign ready_o = (bits_q == '0);
  assign busy_o  = (bits_q != '0);
  assign tx_o    = (bits_q == '0) | shift_q[0];

endmodule
