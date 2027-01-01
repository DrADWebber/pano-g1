// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The 6581 of the Commodore 64: its sound chip. Three voices, each a 24-bit oscillator and an envelope.
//
// One set of logic takes the voices in turn, in the clocks after tick_i. Their state moves past it: place 0 has the
// voice whose turn it is, and place 2 the one before, which acts on it. After three steps they are back.
//
// An access to the registers may only follow when idle_o is 1, and belongs to the same cycle of the machine.
//
// At the same time, one multiplier does the filter and the volume for the voices of the cycle before.
//
// Not here: the exact shape of combined waveforms, which the original makes by shorting its outputs. They are ANDed.

module c64_sid (
  input  logic              clk_i,
  input  logic              rst_ni,

  input  logic              tick_i,          // only while idle_o
  output logic              idle_o,

  input  logic              reg_we_i,
  input  logic [4:0]        reg_addr_i,
  input  logic [7:0]        reg_wdata_i,
  output logic [7:0]        reg_rdata_o,

  output logic signed [15:0] audio_o         // a new value for each cycle of the machine
);

  typedef enum logic [1:0] {StageRelease, StageAttack, StageDecay} stage_e;

  ///////////////
  // Registers //
  ///////////////

  logic [2:0][15:0] freq_q;
  logic [2:0][11:0] pulse_q;
  logic [2:0][7:0]  ctrl_q, attack_decay_q, sustain_release_q;
  logic [10:0]      cutoff_q;
  logic [3:0]       resonance_q;
  logic [2:0]       routed_q;              // the voices that go through the filter
  logic [7:0]       mode_q;                // no voice 3, high, band, low; volume

  logic [1:0] reg_voice;
  logic [2:0] reg_at;
  always_comb begin
    reg_voice = 2'd3;
    if (reg_addr_i < 5'd7) reg_voice = 2'd0;
    else if (reg_addr_i < 5'd14) reg_voice = 2'd1;
    else if (reg_addr_i < 5'd21) reg_voice = 2'd2;
    reg_at = reg_addr_i[2:0] + 3'(reg_voice);                    // the address - 7 * the voice
  end

  ////////////
  // Voices //
  ////////////

  typedef enum logic [2:0] {StIdle, StOsc, StSync, StEnv, StOut} state_e;

  typedef struct packed {
    logic [23:0] acc;
    logic [22:0] noise;
    logic        rise;                                           // the top bit has just become 1
      stage_e      stage;
    logic [14:0] rate;
    logic [4:0]  slow;
    logic [7:0]  env;
  } voice_t;

  localparam voice_t Silent = '{noise: 23'h7FFFF8, stage: StageRelease, default: '0};

  state_e       state_q;
  logic [1:0]   v_q;                                             // the voice in place 0
  voice_t [2:0] voice_q;
  voice_t       voice, voice_d;

  logic [15:0]  freq;
  logic [11:0]  pulse;
  logic [7:0]   ctrl, attack_decay, sustain_release;

  assign idle_o          = (state_q == StIdle);
  assign voice           = voice_q[0];
  assign freq            = freq_q[v_q];
  assign attack_decay    = attack_decay_q[v_q];
  assign sustain_release = sustain_release_q[v_q];

  logic [23:0] acc_next;
  assign acc_next = voice.acc + 24'(freq);

  // Clocks between two steps of the envelope
  function automatic logic [14:0] period_of(logic [3:0] setting);
    unique case (setting)
      4'd0:    return 15'd9;
      4'd1:    return 15'd32;
      4'd2:    return 15'd63;
      4'd3:    return 15'd95;
      4'd4:    return 15'd149;
      4'd5:    return 15'd220;
      4'd6:    return 15'd267;
      4'd7:    return 15'd313;
      4'd8:    return 15'd392;
      4'd9:    return 15'd977;
      4'd10:   return 15'd1954;
      4'd11:   return 15'd3126;
      4'd12:   return 15'd3907;
      4'd13:   return 15'd11720;
      4'd14:   return 15'd19532;
      default: return 15'd31251;
    endcase
  endfunction

  // It falls more slowly when it is low.
  function automatic logic [4:0] slowness(logic [7:0] level);
    if (level >= 8'd94) return 5'd1;
    if (level >= 8'd55) return 5'd2;
    if (level >= 8'd27) return 5'd4;
    if (level >= 8'd15) return 5'd8;
    if (level >= 8'd7) return 5'd16;
    if (level >= 8'd1) return 5'd30;
    return 5'd1;
  endfunction

  logic [3:0]  rate;
  logic [14:0] rate_next;
  logic [7:0]  floor;
  logic        env_step, fall;

  assign floor = (voice.stage == StageRelease) ? 8'd0 : {2{sustain_release[7:4]}};
  always_comb begin
    unique case (voice.stage)
      StageAttack: rate = attack_decay[7:4];
      StageDecay:  rate = attack_decay[3:0];
      default:     rate = sustain_release[3:0];
    endcase
  end
  assign rate_next = voice.rate + 15'd1;
  assign env_step  = (rate_next == period_of(rate));
  assign fall      = (voice.slow + 5'd1 >= slowness(voice.env));

  always_comb begin
    voice_d = voice;
    unique case (state_q)
      StOsc: begin
        voice_d.rise = 1'b0;
        if (!ctrl[3]) begin
          voice_d.acc  = acc_next;
          voice_d.rise = acc_next[23] & ~voice.acc[23];
          if (acc_next[19] && !voice.acc[19]) begin
            voice_d.noise = {voice.noise[21:0], voice.noise[22] ^ voice.noise[17]};
          end
        end
      end
      StSync: if (ctrl[1] && voice_q[2].rise) voice_d.acc = '0;
      StEnv: begin
        voice_d.rate = env_step ? 15'd0 : rate_next;
        if (env_step && voice.stage == StageAttack) begin
          voice_d.slow = '0;
          if (voice.env != 8'hFF) voice_d.env = voice.env + 8'd1;
          if (voice.env >= 8'hFE) voice_d.stage = StageDecay;
        end else if (env_step) begin
          voice_d.slow = fall ? 5'd0 : voice.slow + 5'd1;
          if (fall && voice.env > floor) voice_d.env = voice.env - 8'd1;
        end
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q           <= StIdle;
      v_q               <= '0;
      freq_q            <= '0;
      pulse_q           <= '0;
      ctrl_q            <= '0;
      attack_decay_q    <= '0;
      sustain_release_q <= '0;
      voice_q           <= {3{Silent}};
      cutoff_q          <= '0;
      resonance_q       <= '0;
      routed_q          <= '0;
      mode_q            <= '0;
    end else begin
      if (state_q == StIdle) begin
        if (tick_i) state_q <= StOsc;
      end else begin
        voice_q <= {voice_d, voice_q[2:1]};
        v_q     <= (v_q == 2'd2) ? 2'd0 : v_q + 2'd1;
        if (v_q == 2'd2) begin
          unique case (state_q)
            StOsc:   state_q <= StSync;
            StSync:  state_q <= StEnv;
            StEnv:   state_q <= StOut;
            default: state_q <= StIdle;
          endcase
        end
      end

      if (reg_we_i) begin
        unique case (reg_addr_i)
          5'h15: cutoff_q[2:0]  <= reg_wdata_i[2:0];
          5'h16: cutoff_q[10:3] <= reg_wdata_i;
          5'h17: {resonance_q, routed_q} <= {reg_wdata_i[7:4], reg_wdata_i[2:0]};
          5'h18: mode_q <= reg_wdata_i;
          default: ;
        endcase
      end
      // With a loop, because synthesis makes shifters of a variable index and a part of the element.
      for (int unsigned i = 0; i < 3; i++) begin
        if (reg_we_i && reg_voice == 2'(i)) begin
          unique case (reg_at)
            3'd0: freq_q[i][7:0]   <= reg_wdata_i;
            3'd1: freq_q[i][15:8]  <= reg_wdata_i;
            3'd2: pulse_q[i][7:0]  <= reg_wdata_i;
            3'd3: pulse_q[i][11:8] <= reg_wdata_i[3:0];
            3'd4: begin
              ctrl_q[i] <= reg_wdata_i;
              if (reg_wdata_i[0] && !ctrl_q[i][0]) voice_q[i].stage <= StageAttack;
              if (!reg_wdata_i[0] && ctrl_q[i][0]) voice_q[i].stage <= StageRelease;
              if (reg_wdata_i[3]) begin
                voice_q[i].acc   <= Silent.acc;
                voice_q[i].noise <= Silent.noise;
              end
            end
            3'd5: attack_decay_q[i]    <= reg_wdata_i;
            3'd6: sustain_release_q[i] <= reg_wdata_i;
            default: ;
          endcase
        end
      end
    end
  end

  ///////////////
  // Waveforms //
  ///////////////

  // While idle, the CPU can read voice 3. It is in place 2 then, and the one before it in place 1.
  logic [23:0] acc;
  logic [22:0] noise;
  logic [11:0] triangle, wave;
  logic        fold;

  assign acc      = idle_o ? voice_q[2].acc : voice.acc;
  assign noise    = idle_o ? voice_q[2].noise : voice.noise;
  assign ctrl     = ctrl_q[idle_o ? 2'd2 : v_q];
  assign pulse    = pulse_q[idle_o ? 2'd2 : v_q];
  assign fold     = acc[23] ^ (ctrl[2] & (idle_o ? voice_q[1].acc[23] : voice_q[2].acc[23]));
  assign triangle = acc[22:11] ^ {12{fold}};

  always_comb begin
    wave = (ctrl[7:4] == '0) ? 12'h000 : 12'hFFF;
    if (ctrl[4]) wave = wave & triangle;
    if (ctrl[5]) wave = wave & acc[23:12];
    if (ctrl[6]) wave = wave & {12{acc[23:12] >= pulse}};
    if (ctrl[7]) begin
      wave = wave & {noise[22], noise[20], noise[16], noise[13],
                     noise[11], noise[7], noise[4], noise[2], 4'd0};
    end
  end

  logic unused_bits;
  assign unused_bits = ^{ctrl[0], acc[10:0], noise[21], noise[19:17], noise[15:14], noise[12],
                         noise[10:8], noise[6:5], noise[3], noise[1:0]};

  ///////////////////////
  // Filter and volume //
  ///////////////////////

  // The tables are for the 6581, from measurements of a good model of it. The filter is a state variable filter that
  // runs at the chip's own clock. A voice at full volume is +-32640, and low_q and band_q have 8 more bits below that.

  // 2 pi f / 985,248 Hz * 2^19 for every 32nd cutoff. The rest is interpolated.
  function automatic logic [16:0] cutoff(logic [5:0] i);
    unique case (i)
      6'd0:   return 17'd2473;
      6'd1:   return 17'd2700;
      6'd2:   return 17'd2943;
      6'd3:   return 17'd3119;
      6'd4:   return 17'd3216;
      6'd5:   return 17'd3317;
      6'd6:   return 17'd3317;
      6'd7:   return 17'd3397;
      6'd8:   return 17'd3510;
      6'd9:   return 17'd3886;
      6'd10:  return 17'd4444;
      6'd11:  return 17'd5427;
      6'd12:  return 17'd6608;
      6'd13:  return 17'd8348;
      6'd14:  return 17'd9853;
      6'd15:  return 17'd11593;
      6'd16:  return 17'd13736;
      6'd17:  return 17'd16197;
      6'd18:  return 17'd18871;
      6'd19:  return 17'd22075;
      6'd20:  return 17'd25332;
      6'd21:  return 17'd27832;
      6'd22:  return 17'd30701;
      6'd23:  return 17'd33175;
      6'd24:  return 17'd35916;
      6'd25:  return 17'd39089;
      6'd26:  return 17'd42274;
      6'd27:  return 17'd45070;
      6'd28:  return 17'd47444;
      6'd29:  return 17'd49647;
      6'd30:  return 17'd51071;
      6'd31:  return 17'd51965;
      6'd32:  return 17'd52585;
      6'd33:  return 17'd53848;
      6'd34:  return 17'd56326;
      6'd35:  return 17'd58867;
      6'd36:  return 17'd61118;
      6'd37:  return 17'd63248;
      6'd38:  return 17'd64793;
      6'd39:  return 17'd65602;
      6'd40:  return 17'd66466;
      6'd41:  return 17'd67321;
      6'd42:  return 17'd68416;
      6'd43:  return 17'd70424;
      6'd44:  return 17'd71337;
      6'd45:  return 17'd72013;
      default: return 17'd72286;
    endcase
  endfunction

  // 1 / Q * 2^14 for each resonance
  function automatic logic [15:0] damping(logic [3:0] i);
    unique case (i)
      4'd0:   return 16'd60621;
      4'd1:   return 16'd53050;
      4'd2:   return 16'd46426;
      4'd3:   return 16'd40627;
      4'd4:   return 16'd35553;
      4'd5:   return 16'd31113;
      4'd6:   return 16'd27229;
      4'd7:   return 16'd23827;
      4'd8:   return 16'd20852;
      4'd9:   return 16'd18248;
      4'd10:  return 16'd15969;
      4'd11:  return 16'd13974;
      4'd12:  return 16'd12229;
      4'd13:  return 16'd10702;
      4'd14:  return 16'd9365;
      default: return 16'd8195;
    endcase
  endfunction

  // Resonance also moves the frequency: * 2^16
  function automatic logic [15:0] shift(logic [3:0] i);
    unique case (i)
      4'd0:   return 16'd65535;
      4'd1:   return 16'd63386;
      4'd2:   return 16'd61308;
      4'd3:   return 16'd59297;
      4'd4:   return 16'd57351;
      4'd5:   return 16'd55470;
      4'd6:   return 16'd53651;
      4'd7:   return 16'd51891;
      4'd8:   return 16'd50189;
      4'd9:   return 16'd48544;
      4'd10:  return 16'd46951;
      4'd11:  return 16'd45410;
      4'd12:  return 16'd43921;
      4'd13:  return 16'd42481;
      4'd14:  return 16'd41087;
      default: return 16'd39739;
    endcase
  endfunction

  // Gain of the band pass * 2^14
  function automatic logic [14:0] band_gain(logic [3:0] i);
    unique case (i)
      4'd0:   return 15'd31515;
      4'd1:   return 15'd29482;
      4'd2:   return 15'd27580;
      4'd3:   return 15'd25800;
      4'd4:   return 15'd24135;
      4'd5:   return 15'd22578;
      4'd6:   return 15'd21121;
      4'd7:   return 15'd19758;
      4'd8:   return 15'd18483;
      4'd9:   return 15'd17291;
      default: return 15'd16384;
    endcase
  endfunction

  // clamps to 18 bits, for the multiplier
  function automatic logic signed [17:0] clamp18(logic signed [21:0] v);
    if (v > 22'sd131071) return 18'sh1FFFF;
    if (v < -22'sd131072) return 18'sh20000;
    return v[17:0];
  endfunction

  logic signed [17:0] mul_a, mul_b;
  logic signed [35:0] product;
  assign product = mul_a * mul_b;

  logic        [16:0] w_q;               // what cutoff and resonance make together
  logic signed [18:0] direct_q, filtered_q;                      // sums of voices
  logic signed [26:0] low_q, band_q;
  logic signed [18:0] high_q;
  logic signed [21:0] mixed_q;
  logic signed [30:0] scaled_q;
  logic signed [38:0] dc_q;
  logic signed [15:0] audio_q;

  logic        [5:0]  cutoff_at;
  logic signed [18:0] voice_out;
  logic signed [21:0] high_new;
  logic signed [23:0] total;
  logic signed [31:0] no_dc;
  logic        [11:0] wave_mixed;
  logic        [11:0] volume;

  // Combined waveforms are much quieter in the original.
  always_comb begin
    unique case (ctrl[7:4])
      4'd3:       wave_mixed = 12'(wave[11:3]) - 12'(wave[11:5]);
      4'd5:       wave_mixed = 12'(wave[11:1]) - 12'(wave[11:4]);
      4'd6, 4'd7: wave_mixed = '0;
      default:    wave_mixed = wave;
    endcase
  end

  assign cutoff_at = cutoff_q[10:5] + 6'(v_q[0] & (cutoff_q[10:5] != '1));
  assign volume    = 12'(mode_q[3:0]) * 12'd221;
  assign voice_out = 19'(product >>> 4);
  assign high_new  = 22'(filtered_q) - 22'(low_q >>> 8) - 22'(product >>> 13);
  // 25/32 for all of the filter, and the constant that the chip adds. With it, programs play samples by changing only
  // the volume.
  assign total     = 24'(direct_q) + 24'((27'(mixed_q) * 27'sd25) >>> 5) + 24'sd81600;
  assign no_dc     = 32'(scaled_q) - 32'(dc_q >>> 8);

  always_comb begin
    mul_a = '0;
    mul_b = '0;
    unique case ({state_q, v_q})
      {StOsc, 2'd1}: begin                                       // between two points of the table
        mul_a = 18'(cutoff(cutoff_at)) - 18'(w_q);
        mul_b = 18'(cutoff_q[4:0]);
      end
      {StOsc, 2'd2}: begin
        mul_a = {1'b0, w_q};
        mul_b = {2'b00, shift(resonance_q)};
      end
      {StSync, 2'd0}: begin
        mul_a = 18'(band_q >>> 9);
        mul_b = {2'b00, damping(resonance_q)};
      end
      {StSync, 2'd1}: begin
        mul_a = high_q[18:1];
        mul_b = {1'b0, w_q};
      end
      {StSync, 2'd2}: begin
        mul_a = 18'(band_q >>> 9);
        mul_b = {1'b0, w_q};
      end
      {StEnv, 2'd0}: begin
        mul_a = 18'(band_q >>> 9);
        mul_b = {3'b000, band_gain(resonance_q)};
      end
      {StEnv, 2'd2}: begin
        mul_a = clamp18(22'(total >>> 2));
        mul_b = {6'd0, volume};
      end
      {StOut, 2'd0}, {StOut, 2'd1}, {StOut, 2'd2}: begin
        mul_a = 18'(wave_mixed) - 18'd2048;
        mul_b = {10'd0, voice.env};
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      w_q        <= '0;
      direct_q   <= '0;
      filtered_q <= '0;
      low_q      <= '0;
      band_q     <= '0;
      high_q     <= '0;
      mixed_q    <= '0;
      scaled_q   <= '0;
      dc_q       <= '0;
      audio_q    <= '0;
    end else begin
      unique case ({state_q, v_q})
        {StOsc, 2'd0}:  w_q <= cutoff(cutoff_at);
        {StOsc, 2'd1}:  w_q <= w_q + 17'(product >>> 5);
        {StOsc, 2'd2}:  w_q <= product[32:16];
        {StSync, 2'd0}: high_q <= (high_new > 22'sd262143) ? 19'sh3FFFF :
                                  (high_new < -22'sd262144) ? 19'sh40000 : high_new[18:0];
        {StSync, 2'd1}: band_q <= band_q + 27'(product >>> 10);
        {StSync, 2'd2}: low_q  <= low_q + 27'(product >>> 10);
        {StEnv, 2'd0}: begin
          mixed_q <= (mode_q[4] ? 22'(low_q >>> 8) : 22'sd0) +
                     (mode_q[5] ? 22'(product >>> 13) : 22'sd0) +
                     (mode_q[6] ? 22'((24'(high_q) * 24'sd23) >>> 5) : 22'sd0);
        end
        {StEnv, 2'd2}:  scaled_q <= 31'(product);
        {StOut, 2'd0}: begin
          audio_q <= (no_dc >= 32'sd134217728) ? 16'sh7FFF :
                     (no_dc < -32'sd134217728) ? 16'sh8000 : 16'(no_dc >>> 12);
          dc_q    <= dc_q + 39'((40'(scaled_q) * 40'sd256 - 40'(dc_q)) >>> 17);
        end
        default: ;
      endcase
      if (state_q == StOut) begin
        direct_q   <= ((v_q == 2'd0) ? 19'sd0 : direct_q) +
                      ((routed_q[v_q] || (v_q == 2'd2 && mode_q[7])) ? 19'sd0 : voice_out);
        filtered_q <= ((v_q == 2'd0) ? 19'sd0 : filtered_q) + (routed_q[v_q] ? voice_out : 19'sd0);
      end
    end
  end

  assign audio_o = audio_q;

  always_comb begin
    unique case (reg_addr_i)
      5'h19, 5'h1A: reg_rdata_o = 8'hFF;                         // no paddles
      5'h1B:        reg_rdata_o = wave[11:4];
      5'h1C:        reg_rdata_o = voice_q[2].env;
      default:      reg_rdata_o = 8'h00;
    endcase
  end

endmodule
