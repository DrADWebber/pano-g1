// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The sound of a Spectrum 128: an AY-3-8912, together with the speaker that every Spectrum has. tick_i comes after every
// 16 cycles of the CPU, and only when idle_o is 1.

module zx_ay (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        tick_i,
  output logic        idle_o,

  input  logic        select_i,       // wdata_i is the number of a register. Only when idle_o is 1
  input  logic        we_i,
  input  logic [7:0]  wdata_i,
  output logic [7:0]  rdata_o,

  input  logic [1:0]  speaker_i,      // speaker, and the signal to the tape
  output logic [14:0] audio_o         // 0 to 20478
);

  typedef enum logic [2:0] {StIdle, StTone, StNoise, StEnvelope, StSum} state_e;

  state_e           state_q;
  logic [1:0]       ch_q;

  logic [3:0]       select_q;
  logic [15:0][7:0] r_q;
  logic [2:0][11:0] count_q;
  logic [2:0]       high_q;
  logic [4:0]       noise_count_q;
  logic             noise_wait_q;
  logic [16:0]      noise_q;
  logic [15:0]      env_count_q;
  logic [4:0]       env_step_q, env_level_q;
  logic             env_up_q, env_hold_q;
  logic [15:0]      sum_q;

  assign idle_o = (state_q == StIdle);

  function automatic logic [7:0] mask(logic [3:0] number);
    unique case (number)
      4'd1, 4'd3, 4'd5, 4'd13: return 8'h0F;
      4'd6, 4'd8, 4'd9, 4'd10: return 8'h1F;
      default:                 return 8'hFF;
    endcase
  endfunction

  // Nothing is at the chip's own port.
  assign rdata_o = (select_q == 4'd14 && !r_q[7][6]) ? 8'hFF : r_q[select_q];

  function automatic logic [12:0] level(logic [3:0] number);
    unique case (number)
      4'd0:    return 13'd0;
      4'd1:    return 13'd82;
      4'd2:    return 13'd118;
      4'd3:    return 13'd172;
      4'd4:    return 13'd251;
      4'd5:    return 13'd373;
      4'd6:    return 13'd528;
      4'd7:    return 13'd879;
      4'd8:    return 13'd1037;
      4'd9:    return 13'd1679;
      4'd10:   return 13'd2393;
      4'd11:   return 13'd3054;
      4'd12:   return 13'd4034;
      4'd13:   return 13'd5204;
      4'd14:   return 13'd6599;
      default: return 13'd8191;
    endcase
  endfunction

  function automatic logic [14:0] speaker_level(logic [1:0] number);
    unique case (number)
      2'd0:    return 15'd0;
      2'd1:    return 15'd1500;
      2'd2:    return 15'd14884;
      default: return 15'd16384;
    endcase
  endfunction

  // A counter starts again when it reaches its period. A period of 0 is as short as 1.
  logic [15:0] count, period, count_next;
  logic        wrap;
  always_comb begin
    unique case (state_q)
      StNoise: begin
        count  = {11'd0, noise_count_q};
        period = {11'd0, r_q[6][4:0]};
      end
      StEnvelope: begin
        count  = env_count_q;
        period = {r_q[12], r_q[11]};
      end
      default: begin
        count  = {4'd0, count_q[ch_q]};
        period = {4'd0, r_q[{1'b0, ch_q, 1'b1}][3:0], r_q[{1'b0, ch_q, 1'b0}]};
      end
    endcase
    count_next = count + 16'd1;
    wrap       = (count_next >= period);
    if (wrap) count_next = '0;
  end

  // A channel is on when each of tone and noise is high, or does not count.
  logic        on;
  logic [4:0]  volume;
  logic [15:0] sum, total;
  assign on     = (high_q[ch_q] | r_q[7][{1'b0, ch_q}]) &
                  (noise_q[0] | r_q[7][{1'b0, ch_q} + 3'd3]);
  assign volume = r_q[{2'b10, ch_q}][4:0];
  assign sum    = sum_q + (on ? {3'd0, level(volume[4] ? env_level_q[4:1] : volume[3:0])} : 16'd0);
  assign total  = sum + {1'b0, speaker_level(speaker_i)};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= StIdle;
      ch_q          <= '0;
      select_q      <= '0;
      r_q           <= '0;
      count_q       <= '0;
      high_q        <= '0;
      noise_count_q <= '0;
      noise_wait_q  <= 1'b0;
      noise_q       <= 17'd1;
      env_count_q   <= '0;
      env_step_q    <= '0;
      env_level_q   <= '0;
      env_up_q      <= 1'b0;
      env_hold_q    <= 1'b1;
      sum_q         <= '0;
      audio_o       <= '0;
    end else begin
      if (select_i) select_q <= wdata_i[3:0];
      if (we_i) begin
        for (int unsigned i = 0; i < 16; i++) begin
          if (select_q == 4'(i)) r_q[i] <= wdata_i & mask(4'(i));
        end
        if (select_q == 4'd13) begin
          env_count_q <= '0;
          env_step_q  <= '0;
          env_hold_q  <= 1'b0;
          env_up_q    <= wdata_i[2];
          env_level_q <= {5{~wdata_i[2]}};
        end
      end

      unique case (state_q)
        StIdle: if (tick_i) state_q <= StTone;
        StTone: begin
          ch_q <= ch_q + 2'd1;
          for (int unsigned i = 0; i < 3; i++) begin
            if (ch_q == 2'(i)) begin
              count_q[i] <= count_next[11:0];
              high_q[i]  <= high_q[i] ^ wrap;
            end
          end
          if (ch_q == 2'd2) begin
            ch_q    <= '0;
            state_q <= StNoise;
          end
        end
        StNoise: begin
          // Every other time
          noise_wait_q <= ~noise_wait_q;
          if (!noise_wait_q) begin
            noise_count_q <= count_next[4:0];
            if (wrap) noise_q <= {noise_q[0] ^ noise_q[3], noise_q[16:1]};
          end
          state_q <= StEnvelope;
        end
        StEnvelope: begin
          if (!env_hold_q) begin
            env_count_q <= count_next;
            if (wrap) begin
              env_step_q  <= env_step_q + 5'd1;
              env_level_q <= env_level_q + (env_up_q ? 5'd1 : 5'h1F);
              if (env_step_q == '1) begin
                // The end of a ramp. Its shape: 3 go on, 2 up, 1 change the direction, 0 stay there
                if (!r_q[13][3]) begin
                  env_hold_q  <= 1'b1;
                  env_level_q <= '0;
                end else if (r_q[13][0]) begin
                  env_hold_q  <= 1'b1;
                  env_level_q <= {5{env_up_q ^ r_q[13][1]}};
                end else begin
                  env_up_q    <= env_up_q ^ r_q[13][1];
                  env_level_q <= {5{~(env_up_q ^ r_q[13][1])}};
                end
              end
            end
          end
          sum_q   <= '0;
          state_q <= StSum;
        end
        StSum: begin
          ch_q  <= ch_q + 2'd1;
          sum_q <= sum;
          if (ch_q == 2'd2) begin
            ch_q    <= '0;
            audio_o <= total[15:1];
            state_q <= StIdle;
          end
        end
        default: state_q <= StIdle;
      endcase
    end
  end

  logic unused;
  assign unused = total[0];

endmodule
