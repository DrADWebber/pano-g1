// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Turns the sound of an emulated machine into samples for the codec, one for each 20.48 us of the original's
// time, which are 512 of our clocks.
//
// The machine stops for the memory and then hurries. So the samples follow its time and not ours, and apb_audio makes
// them even again. A sample is the average of 16 values, which removes most of what is too high to be heard.
//
// Gain and cost are the speed of the machine: cost / gain of our clocks for each of its own.

module machine_sound (
  input  logic               clk_i,
  input  logic               rst_ni,

  input  logic [4:0]         passed_i,     // clocks of the original that pass now
  input  logic [15:0]        gain_i,
  input  logic [15:0]        cost_i,
  input  logic signed [15:0] audio_l_i,
  input  logic signed [15:0] audio_r_i,

  output logic               valid_o,
  output logic signed [15:0] audio_l_o,
  output logic signed [15:0] audio_r_o
);

  logic [4:0]         passed_q;
  logic [23:0]        time_q, limit;       // what has passed since the last value, times gain
  logic               take;
  logic [3:0]         count_q;
  logic signed [19:0] sum_l_q, sum_r_q, sum_l, sum_r;

  assign limit = {3'd0, gain_i, 5'd0};     // 512 / 16 clocks
  assign take  = (time_q >= limit);
  assign sum_l = sum_l_q + 20'(audio_l_i);
  assign sum_r = sum_r_q + 20'(audio_r_i);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      passed_q  <= '0;
      time_q    <= '0;
      count_q   <= '0;
      sum_l_q   <= '0;
      sum_r_q   <= '0;
      valid_o   <= 1'b0;
      audio_l_o <= '0;
      audio_r_o <= '0;
    end else begin
      passed_q <= passed_i;
      time_q   <= time_q + 24'(21'(passed_q) * 21'(cost_i)) - (take ? limit : 24'd0);
      valid_o  <= 1'b0;
      if (take) begin
        count_q <= count_q + 4'd1;
        sum_l_q <= sum_l;
        sum_r_q <= sum_r;
        if (count_q == '1) begin
          sum_l_q   <= '0;
          sum_r_q   <= '0;
          valid_o   <= 1'b1;
          audio_l_o <= sum_l[19:4];
          audio_r_o <= sum_r[19:4];
        end
      end
    end
  end

endmodule
