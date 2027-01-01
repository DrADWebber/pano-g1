// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// UART receiver. tick_i pulses 16 times per bit. rx_i must already be synchronous to clk_i.
//
// Each bit is the majority of three samples around its middle. Only the first stop bit is checked.

module uart_rx (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  logic       tick_i,

  input  logic [1:0] data_bits_i,  // 0 to 3 for 5 to 8 bits
  input  logic       parity_en_i,
  input  logic       parity_even_i,
  input  logic       parity_stick_i,

  input  logic       rx_i,
  output logic       valid_o,      // one-cycle pulse with the fields below
  output logic [7:0] data_o,
  output logic       parity_err_o,
  output logic       frame_err_o,
  output logic       break_o
);

  typedef enum logic [2:0] {
    StIdle,
    StStart,
    StData,
    StParity,
    StStop,
    StWaitHigh  // after a break or a framing error, wait for the line to return high
  } state_e;

  state_e     state_q, state_d;
  logic [3:0] tick_cnt_q, tick_cnt_d;
  logic [2:0] bit_cnt_q, bit_cnt_d;
  logic [7:0] data_q, data_d;
  logic       parity_bit_q, parity_bit_d;
  logic [1:0] sample_q, sample_d;
  logic       majority, bit_done;
  logic       parity_expected;

  assign majority        = (sample_q[0] & sample_q[1]) | (rx_i & (sample_q[0] | sample_q[1]));
  assign bit_done        = tick_i & (tick_cnt_q == 4'd8);  // the third sample is taken now
  assign parity_expected = parity_stick_i ? ~parity_even_i : (^data_q ^ ~parity_even_i);

  always_comb begin
    state_d      = state_q;
    tick_cnt_d   = tick_i ? tick_cnt_q + 4'd1 : tick_cnt_q;
    bit_cnt_d    = bit_cnt_q;
    data_d       = data_q;
    parity_bit_d = parity_bit_q;
    sample_d     = sample_q;
    valid_o      = 1'b0;

    if (tick_i && (tick_cnt_q == 4'd6 || tick_cnt_q == 4'd7)) begin
      sample_d = {sample_q[0], rx_i};
    end

    unique case (state_q)
      StIdle: begin
        tick_cnt_d = '0;
        if (!rx_i) begin
          state_d = StStart;
        end
      end

      StStart: begin
        if (bit_done) begin
          data_d       = '0;
          bit_cnt_d    = '0;
          parity_bit_d = 1'b0;
          state_d      = majority ? StIdle : StData;  // a short glitch is not a start bit
        end
      end

      StData: begin
        if (bit_done) begin
          data_d[bit_cnt_q] = majority;
          bit_cnt_d         = bit_cnt_q + 3'd1;
          if (bit_cnt_q == 3'd4 + 3'(data_bits_i)) begin
            state_d = parity_en_i ? StParity : StStop;
          end
        end
      end

      StParity: begin
        if (bit_done) begin
          parity_bit_d = majority;
          state_d      = StStop;
        end
      end

      StStop: begin
        if (bit_done) begin
          valid_o = 1'b1;
          state_d = majority ? StIdle : StWaitHigh;
        end
      end

      StWaitHigh: begin
        if (rx_i) begin
          state_d = StIdle;
        end
      end

      default: state_d = StIdle;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= StIdle;
      tick_cnt_q   <= '0;
      bit_cnt_q    <= '0;
      data_q       <= '0;
      parity_bit_q <= 1'b0;
      sample_q     <= '1;
    end else begin
      state_q      <= state_d;
      tick_cnt_q   <= tick_cnt_d;
      bit_cnt_q    <= bit_cnt_d;
      data_q       <= data_d;
      parity_bit_q <= parity_bit_d;
      sample_q     <= sample_d;
    end
  end

  // A break is an all-zero frame with a low stop bit. It is reported as a framing error as well.
  assign data_o       = data_q;
  assign frame_err_o  = ~majority;
  assign break_o      = ~majority & (data_q == '0) & ~parity_bit_q;
  assign parity_err_o = parity_en_i & (parity_bit_q != parity_expected);

endmodule
