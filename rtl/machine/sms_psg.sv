// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The sound of the Master System: an SN76489, with three tones and noise. The Game Gear can send each of them to the
// left, the right or both. tick_i comes after every 16 cycles of the CPU, and only when idle_o is 1.

module sms_psg (
  input  logic               clk_i,
  input  logic               rst_ni,
  input  logic               ti_i,         // the noise of the original chip, and not of Sega's
  input  logic               tick_i,
  output logic               idle_o,

  input  logic               we_i,         // only when idle_o is 1
  input  logic               stereo_we_i,
  input  logic [7:0]         wdata_i,

  output logic signed [15:0] audio_l_o,
  output logic signed [15:0] audio_r_o
);

  typedef enum logic [1:0] {StIdle, StCount, StSum} state_e;

  state_e          state_q;
  logic [1:0]      ch_q;

  logic [3:0][9:0] period_q, count_q;      // number 3 is the noise
  logic [3:0][3:0] att_q;
  logic [3:0]      high_q;                 // for the noise: the clock of its shift register
  logic [2:0]      latched_q;
  logic [15:0]     noise_q;
  logic [7:0]      stereo_q;

  logic [1:0]      target;
  logic            volume;
  assign target = wdata_i[7] ? wdata_i[6:5] : latched_q[2:1];
  assign volume = wdata_i[7] ? wdata_i[4] : latched_q[0];
  assign idle_o = (state_q == StIdle);

  function automatic logic [12:0] level(logic [3:0] att);
    unique case (att)
      4'd0:    return 13'd8191;
      4'd1:    return 13'd6506;
      4'd2:    return 13'd5168;
      4'd3:    return 13'd4105;
      4'd4:    return 13'd3261;
      4'd5:    return 13'd2590;
      4'd6:    return 13'd2057;
      4'd7:    return 13'd1634;
      4'd8:    return 13'd1298;
      4'd9:    return 13'd1031;
      4'd10:   return 13'd819;
      4'd11:   return 13'd651;
      4'd12:   return 13'd517;
      4'd13:   return 13'd411;
      4'd14:   return 13'd326;
      default: return 13'd0;
    endcase
  endfunction

  logic [9:0]         period, count, reload;
  logic               is_noise, last, high, feedback;
  logic [12:0]        now;
  logic signed [15:0] now_signed, sum_l_q, sum_r_q, sum_l, sum_r;

  assign is_noise = (ch_q == 2'd3);
  assign period   = period_q[ch_q];
  assign count    = count_q[ch_q];
  assign last     = (count <= 10'd1);
  assign now      = level(att_q[ch_q]);
  assign high     = is_noise ? noise_q[0] : high_q[ch_q];

  always_comb begin
    reload = period;
    if (is_noise) begin
      unique case (period[1:0])
        2'd0:    reload = 10'h010;
        2'd1:    reload = 10'h020;
        2'd2:    reload = 10'h040;
        default: reload = (period_q[2] == '0) ? 10'd1 : period_q[2];
      endcase
    end
    feedback = noise_q[0];
    if (period_q[3][2]) feedback = noise_q[0] ^ (ti_i ? noise_q[1] : noise_q[3]);
    now_signed = high ? {3'd0, now} : -{3'd0, now};
    sum_l = sum_l_q + (stereo_q[{1'b1, ch_q}] ? now_signed : '0);
    sum_r = sum_r_q + (stereo_q[{1'b0, ch_q}] ? now_signed : '0);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q   <= StIdle;
      ch_q      <= '0;
      period_q  <= '0;
      count_q   <= '0;
      att_q     <= '1;
      high_q    <= '1;
      latched_q <= '0;
      noise_q   <= 16'h8000;               // nothing hears it before it is set
      stereo_q  <= '1;
      sum_l_q   <= '0;
      sum_r_q   <= '0;
      audio_l_o <= '0;
      audio_r_o <= '0;
    end else begin
      if (stereo_we_i) stereo_q <= wdata_i;
      if (we_i) begin
        if (wdata_i[7]) latched_q <= wdata_i[6:4];
        for (int unsigned i = 0; i < 4; i++) begin
          if (target == 2'(i)) begin
            if (volume) att_q[i] <= wdata_i[3:0];
            else if (i == 3) period_q[i] <= {7'd0, wdata_i[2:0]};
            else if (wdata_i[7]) period_q[i][3:0] <= wdata_i[3:0];
            else period_q[i][9:4] <= wdata_i[5:0];
          end
        end
        if (!volume && target == 2'd3) noise_q <= ti_i ? 16'h4000 : 16'h8000;
      end

      unique case (state_q)
        StIdle: if (tick_i) state_q <= StCount;
        StCount: begin
          ch_q <= ch_q + 2'd1;
          if (is_noise) state_q <= StSum;
          for (int unsigned i = 0; i < 4; i++) begin
            if (ch_q == 2'(i)) begin
              count_q[i] <= last ? reload : count - 10'd1;
              // A tone with a period of 0 or 1 stays high. Games play samples with its volume.
              if (last) high_q[i] <= (i != 3 && period[9:1] == '0) | ~high_q[i];
            end
          end
          if (is_noise && last && !high_q[3]) begin
            noise_q <= {1'b0, noise_q[15:1]};
            if (ti_i) noise_q[14] <= feedback;
            else noise_q[15] <= feedback;
          end
          sum_l_q <= '0;
          sum_r_q <= '0;
        end
        StSum: begin
          ch_q    <= ch_q + 2'd1;
          sum_l_q <= sum_l;
          sum_r_q <= sum_r;
          if (is_noise) begin
            audio_l_o <= sum_l;
            audio_r_o <= sum_r;
            state_q   <= StIdle;
          end
        end
        default: state_q <= StIdle;
      endcase
    end
  end

endmodule
