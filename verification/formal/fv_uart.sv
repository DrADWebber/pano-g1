// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The receiver gets every byte that the transmitter sends, in every format, without errors and in order. The
// ticks of both come at any time, but together.

module fv_uart (
  input logic       clk_i,
  input logic       tick_i,
  input logic       valid_i,
  input logic [7:0] data_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  logic [1:0] bits;             // the format never changes
  logic       two_stop, parity, even, stick;
  always @(posedge clk_i) {bits, two_stop, parity, even, stick} <= {bits, two_stop, parity, even, stick};

  logic       ready, busy, line, valid, parity_err, frame_err, broken;
  logic [7:0] data;

  uart_tx u_tx (
    .clk_i,
    .rst_ni        (rst_n),
    .tick_i,
    .data_bits_i   (bits),
    .two_stop_i    (two_stop),
    .parity_en_i   (parity),
    .parity_even_i (even),
    .parity_stick_i(stick),
    .valid_i,
    .data_i,
    .ready_o       (ready),
    .busy_o        (busy),
    .tx_o          (line)
  );

  uart_rx u_rx (
    .clk_i,
    .rst_ni        (rst_n),
    .tick_i,
    .data_bits_i   (bits),
    .parity_en_i   (parity),
    .parity_even_i (even),
    .parity_stick_i(stick),
    .rx_i          (line),
    .valid_o       (valid),
    .data_o        (data),
    .parity_err_o  (parity_err),
    .frame_err_o   (frame_err),
    .break_o       (broken)
  );

  logic       waiting;          // a byte is on its way
  logic [7:0] sent;

  typedef enum logic [2:0] {StIdle, StStart, StData, StParity, StStop, StWaitHigh} state_e;   // as in uart_rx
  state_e state;
  assign state = state_e'(u_rx.state_q);

  // The frame that belongs to the byte, and where both sides are in it
  logic        parity_bit;
  logic [3:0]  length, index, rx_index, last;     // data bits; the bit at the transmitter, and at the receiver
  logic [19:0] frame;
  logic [7:0]  tx_pos, rx_pos;

  assign parity_bit = stick ? ~even : (^sent ^ ~even);
  assign length     = 4'd5 + 4'(bits);
  assign last       = length + 4'd1 + 4'(parity) + 4'(two_stop);
  assign index      = last + 4'd1 - u_tx.bits_q;
  assign tx_pos     = {index, u_tx.tick_cnt_q};
  assign rx_pos     = {rx_index - 4'(u_rx.tick_cnt_q >= 4'd9), u_rx.tick_cnt_q};
  always_comb begin
    frame = '1;
    frame[0] = 1'b0;
    for (int i = 0; i < 8; i++) if (i < 32'(length)) frame[i+1] = sent[i];
    if (parity) frame[5'(length) + 5'd1] = parity_bit;
    unique case (state)
      StData:   rx_index = 4'd1 + 4'(u_rx.bit_cnt_q);
      StParity: rx_index = length + 4'd1;
      StStop:   rx_index = length + 4'd1 + 4'(parity);
      default:       rx_index = 4'd0;
    endcase
  end

  always @(posedge clk_i) begin
    if (!rst_n) begin
      waiting <= 1'b0;
    end else begin
      if (valid) waiting <= 1'b0;
      if (valid_i && ready) begin
        waiting <= 1'b1;
        sent    <= data_i & (8'hFF >> (2'd3 - bits));
        Kept_A: assert (!waiting || valid);
      end
      if (valid) begin
        Data_A:  assert (waiting && data == sent);
        Clean_A: assert (!parity_err && !frame_err && !broken);
      end
      Idle_A: assert (busy || line);

      // Facts that the proof needs: how far both are in the byte, in ticks. The receiver is at most one tick
      // behind. In the middle of each bit it goes on to the next.
      if (waiting && state != StIdle) begin
        Lag_A:     assert (tx_pos == rx_pos || tx_pos == rx_pos + 8'd1);
        State_A:   assert (state != StWaitHigh);
        Unused_A:  assert ((sent >> length) == '0);
        Skip_A:    assert (state != StParity || parity);
        Bits_A:    assert (state != StData || u_rx.bit_cnt_q <= 3'd4 + 3'(bits));
        for (int i = 0; i < 8; i++) begin
          if (state == StData && i >= 32'(u_rx.bit_cnt_q)) assert (!u_rx.data_q[i]);
        end
        if (state == StData) begin
          assert ((u_rx.data_q ^ sent) << (4'd8 - {1'b0, u_rx.bit_cnt_q}) == '0 || u_rx.bit_cnt_q == '0);
        end
        if (state == StParity || state == StStop) Got_A: assert (u_rx.data_q == sent);
        if (state == StData || state == StParity) assert (!u_rx.parity_bit_q);
        if (state == StStop) ParityBit_A: assert (u_rx.parity_bit_q == (parity & parity_bit));
        if (u_rx.tick_cnt_q == 4'd7) assert (u_rx.sample_q[0] == line);
        if (u_rx.tick_cnt_q == 4'd8) assert (u_rx.sample_q == {2{line}});
      end
      if (waiting) Shift_A: assert (busy && u_tx.shift_q == 10'(frame >> index) && index <= last);
      if (waiting && state == StIdle) First_A: assert (tx_pos == '0);
      if (!waiting) Rest_A: assert (state == StIdle && (!busy || u_tx.shift_q == '1));
      Start_C: cover (valid_i && ready && !waiting && data_i == 8'h55);
    end
  end

endmodule
