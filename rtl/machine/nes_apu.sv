// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The sound of the NES (NTSC), a part of its CPU chip 2A03: two pulse channels, a triangle, noise, and a channel that
// plays samples from memory (DMC). It also has a timer that can interrupt the CPU.
//
// tick_i is one cycle of the CPU. An access to the registers may only follow when idle_o is 1, and belongs to the same
// cycle.

module nes_apu (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        tick_i,
  output logic        idle_o,          // from the clock after tick_i
  output logic        irq_o,

  input  logic        reg_we_i,
  input  logic [4:0]  reg_addr_i,      // 0x4000 to 0x4017
  input  logic [7:0]  reg_wdata_i,
  input  logic        status_re_i,     // 0x4015 is read
  output logic [7:0]  status_o,

  output logic        dmc_wants_o,     // the sample channel needs a byte
  output logic [15:0] dmc_addr_o,
  input  logic        dmc_fill_i,      // here it is
  input  logic [7:0]  dmc_data_i,

  output logic [14:0] audio_o          // up to 30000
);

  ////////////
  // Tables //
  ////////////

  // How long a note lasts, for the upper 5 bits of a channel's last register
  function automatic logic [7:0] length_of(logic [4:0] i);
    unique case (i)
      5'd0:     return 8'd10;
      5'd1:     return 8'd254;
      5'd2:     return 8'd20;
      5'd3:     return 8'd2;
      5'd4:     return 8'd40;
      5'd5:     return 8'd4;
      5'd6:     return 8'd80;
      5'd7:     return 8'd6;
      5'd8:     return 8'd160;
      5'd9:     return 8'd8;
      5'd10:    return 8'd60;
      5'd11:    return 8'd10;
      5'd12:    return 8'd14;
      5'd13:    return 8'd12;
      5'd14:    return 8'd26;
      5'd15:    return 8'd14;
      5'd16:    return 8'd12;
      5'd17:    return 8'd16;
      5'd18:    return 8'd24;
      5'd19:    return 8'd18;
      5'd20:    return 8'd48;
      5'd21:    return 8'd20;
      5'd22:    return 8'd96;
      5'd23:    return 8'd22;
      5'd24:    return 8'd192;
      5'd25:    return 8'd24;
      5'd26:    return 8'd72;
      5'd27:    return 8'd26;
      5'd28:    return 8'd16;
      5'd29:    return 8'd28;
      5'd30:    return 8'd32;
      default:  return 8'd30;
    endcase
  endfunction

  // CPU cycles
  function automatic logic [11:0] noise_period(logic [3:0] i);
    unique case (i)
      4'd0:     return 12'd4;
      4'd1:     return 12'd8;
      4'd2:     return 12'd16;
      4'd3:     return 12'd32;
      4'd4:     return 12'd64;
      4'd5:     return 12'd96;
      4'd6:     return 12'd128;
      4'd7:     return 12'd160;
      4'd8:     return 12'd202;
      4'd9:     return 12'd254;
      4'd10:    return 12'd380;
      4'd11:    return 12'd508;
      4'd12:    return 12'd762;
      4'd13:    return 12'd1016;
      4'd14:    return 12'd2034;
      default:  return 12'd4068;
    endcase
  endfunction

  // CPU cycles
  function automatic logic [8:0] dmc_period(logic [3:0] i);
    unique case (i)
      4'd0:     return 9'd428;
      4'd1:     return 9'd380;
      4'd2:     return 9'd340;
      4'd3:     return 9'd320;
      4'd4:     return 9'd286;
      4'd5:     return 9'd254;
      4'd6:     return 9'd226;
      4'd7:     return 9'd214;
      4'd8:     return 9'd190;
      4'd9:     return 9'd160;
      4'd10:    return 9'd142;
      4'd11:    return 9'd128;
      4'd12:    return 9'd106;
      4'd13:    return 9'd84;
      4'd14:    return 9'd72;
      default:  return 9'd54;
    endcase
  endfunction

  // 30000 * 95.88 / (8128 / i + 100), the loudness of both pulse channels together
  function automatic logic [14:0] pulse_mix(logic [4:0] i);
    unique case (i)
      5'd0:     return 15'd0;
      5'd1:     return 15'd349;
      5'd2:     return 15'd690;
      5'd3:     return 15'd1023;
      5'd4:     return 15'd1349;
      5'd5:     return 15'd1666;
      5'd6:     return 15'd1977;
      5'd7:     return 15'd2280;
      5'd8:     return 15'd2577;
      5'd9:     return 15'd2867;
      5'd10:    return 15'd3151;
      5'd11:    return 15'd3428;
      5'd12:    return 15'd3700;
      5'd13:    return 15'd3966;
      5'd14:    return 15'd4226;
      5'd15:    return 15'd4481;
      5'd16:    return 15'd4730;
      5'd17:    return 15'd4975;
      5'd18:    return 15'd5215;
      5'd19:    return 15'd5449;
      5'd20:    return 15'd5680;
      5'd21:    return 15'd5905;
      5'd22:    return 15'd6127;
      5'd23:    return 15'd6344;
      5'd24:    return 15'd6557;
      5'd25:    return 15'd6766;
      5'd26:    return 15'd6971;
      5'd27:    return 15'd7172;
      5'd28:    return 15'd7369;
      5'd29:    return 15'd7563;
      default:  return 15'd7754;
    endcase
  endfunction

  // 30000 * 163.67 / (24329 / i + 100), of the other three
  function automatic logic [14:0] other_mix(logic [7:0] i);
    unique case (i)
      8'd0:     return 15'd0;
      8'd1:     return 15'd200;
      8'd2:     return 15'd400;
      8'd3:     return 15'd598;
      8'd4:     return 15'd794;
      8'd5:     return 15'd988;
      8'd6:     return 15'd1181;
      8'd7:     return 15'd1373;
      8'd8:     return 15'd1563;
      8'd9:     return 15'd1751;
      8'd10:    return 15'd1938;
      8'd11:    return 15'd2123;
      8'd12:    return 15'd2308;
      8'd13:    return 15'd2490;
      8'd14:    return 15'd2671;
      8'd15:    return 15'd2851;
      8'd16:    return 15'd3029;
      8'd17:    return 15'd3206;
      8'd18:    return 15'd3382;
      8'd19:    return 15'd3556;
      8'd20:    return 15'd3729;
      8'd21:    return 15'd3901;
      8'd22:    return 15'd4071;
      8'd23:    return 15'd4240;
      8'd24:    return 15'd4408;
      8'd25:    return 15'd4575;
      8'd26:    return 15'd4740;
      8'd27:    return 15'd4904;
      8'd28:    return 15'd5067;
      8'd29:    return 15'd5229;
      8'd30:    return 15'd5389;
      8'd31:    return 15'd5549;
      8'd32:    return 15'd5707;
      8'd33:    return 15'd5864;
      8'd34:    return 15'd6020;
      8'd35:    return 15'd6175;
      8'd36:    return 15'd6329;
      8'd37:    return 15'd6481;
      8'd38:    return 15'd6633;
      8'd39:    return 15'd6783;
      8'd40:    return 15'd6932;
      8'd41:    return 15'd7081;
      8'd42:    return 15'd7228;
      8'd43:    return 15'd7374;
      8'd44:    return 15'd7520;
      8'd45:    return 15'd7664;
      8'd46:    return 15'd7807;
      8'd47:    return 15'd7949;
      8'd48:    return 15'd8091;
      8'd49:    return 15'd8231;
      8'd50:    return 15'd8370;
      8'd51:    return 15'd8509;
      8'd52:    return 15'd8646;
      8'd53:    return 15'd8783;
      8'd54:    return 15'd8918;
      8'd55:    return 15'd9053;
      8'd56:    return 15'd9187;
      8'd57:    return 15'd9320;
      8'd58:    return 15'd9452;
      8'd59:    return 15'd9583;
      8'd60:    return 15'd9713;
      8'd61:    return 15'd9843;
      8'd62:    return 15'd9971;
      8'd63:    return 15'd10099;
      8'd64:    return 15'd10226;
      8'd65:    return 15'd10352;
      8'd66:    return 15'd10477;
      8'd67:    return 15'd10602;
      8'd68:    return 15'd10725;
      8'd69:    return 15'd10848;
      8'd70:    return 15'd10970;
      8'd71:    return 15'd11092;
      8'd72:    return 15'd11212;
      8'd73:    return 15'd11332;
      8'd74:    return 15'd11451;
      8'd75:    return 15'd11569;
      8'd76:    return 15'd11687;
      8'd77:    return 15'd11804;
      8'd78:    return 15'd11920;
      8'd79:    return 15'd12035;
      8'd80:    return 15'd12150;
      8'd81:    return 15'd12264;
      8'd82:    return 15'd12377;
      8'd83:    return 15'd12490;
      8'd84:    return 15'd12601;
      8'd85:    return 15'd12713;
      8'd86:    return 15'd12823;
      8'd87:    return 15'd12933;
      8'd88:    return 15'd13042;
      8'd89:    return 15'd13151;
      8'd90:    return 15'd13258;
      8'd91:    return 15'd13366;
      8'd92:    return 15'd13472;
      8'd93:    return 15'd13578;
      8'd94:    return 15'd13684;
      8'd95:    return 15'd13788;
      8'd96:    return 15'd13892;
      8'd97:    return 15'd13996;
      8'd98:    return 15'd14099;
      8'd99:    return 15'd14201;
      8'd100:   return 15'd14303;
      8'd101:   return 15'd14404;
      8'd102:   return 15'd14504;
      8'd103:   return 15'd14604;
      8'd104:   return 15'd14703;
      8'd105:   return 15'd14802;
      8'd106:   return 15'd14900;
      8'd107:   return 15'd14998;
      8'd108:   return 15'd15095;
      8'd109:   return 15'd15192;
      8'd110:   return 15'd15288;
      8'd111:   return 15'd15383;
      8'd112:   return 15'd15478;
      8'd113:   return 15'd15572;
      8'd114:   return 15'd15666;
      8'd115:   return 15'd15759;
      8'd116:   return 15'd15852;
      8'd117:   return 15'd15944;
      8'd118:   return 15'd16036;
      8'd119:   return 15'd16128;
      8'd120:   return 15'd16218;
      8'd121:   return 15'd16309;
      8'd122:   return 15'd16398;
      8'd123:   return 15'd16488;
      8'd124:   return 15'd16576;
      8'd125:   return 15'd16665;
      8'd126:   return 15'd16753;
      8'd127:   return 15'd16840;
      8'd128:   return 15'd16927;
      8'd129:   return 15'd17013;
      8'd130:   return 15'd17099;
      8'd131:   return 15'd17185;
      8'd132:   return 15'd17270;
      8'd133:   return 15'd17354;
      8'd134:   return 15'd17438;
      8'd135:   return 15'd17522;
      8'd136:   return 15'd17605;
      8'd137:   return 15'd17688;
      8'd138:   return 15'd17771;
      8'd139:   return 15'd17853;
      8'd140:   return 15'd17934;
      8'd141:   return 15'd18015;
      8'd142:   return 15'd18096;
      8'd143:   return 15'd18176;
      8'd144:   return 15'd18256;
      8'd145:   return 15'd18335;
      8'd146:   return 15'd18414;
      8'd147:   return 15'd18493;
      8'd148:   return 15'd18571;
      8'd149:   return 15'd18649;
      8'd150:   return 15'd18727;
      8'd151:   return 15'd18804;
      8'd152:   return 15'd18880;
      8'd153:   return 15'd18956;
      8'd154:   return 15'd19032;
      8'd155:   return 15'd19108;
      8'd156:   return 15'd19183;
      8'd157:   return 15'd19258;
      8'd158:   return 15'd19332;
      8'd159:   return 15'd19406;
      8'd160:   return 15'd19480;
      8'd161:   return 15'd19553;
      8'd162:   return 15'd19626;
      8'd163:   return 15'd19698;
      8'd164:   return 15'd19771;
      8'd165:   return 15'd19842;
      8'd166:   return 15'd19914;
      8'd167:   return 15'd19985;
      8'd168:   return 15'd20056;
      8'd169:   return 15'd20126;
      8'd170:   return 15'd20196;
      8'd171:   return 15'd20266;
      8'd172:   return 15'd20336;
      8'd173:   return 15'd20405;
      8'd174:   return 15'd20473;
      8'd175:   return 15'd20542;
      8'd176:   return 15'd20610;
      8'd177:   return 15'd20678;
      8'd178:   return 15'd20745;
      8'd179:   return 15'd20812;
      8'd180:   return 15'd20879;
      8'd181:   return 15'd20946;
      8'd182:   return 15'd21012;
      8'd183:   return 15'd21078;
      8'd184:   return 15'd21143;
      8'd185:   return 15'd21209;
      8'd186:   return 15'd21274;
      8'd187:   return 15'd21338;
      8'd188:   return 15'd21403;
      8'd189:   return 15'd21467;
      8'd190:   return 15'd21531;
      8'd191:   return 15'd21594;
      8'd192:   return 15'd21657;
      8'd193:   return 15'd21720;
      8'd194:   return 15'd21783;
      8'd195:   return 15'd21845;
      8'd196:   return 15'd21907;
      8'd197:   return 15'd21969;
      8'd198:   return 15'd22030;
      8'd199:   return 15'd22092;
      8'd200:   return 15'd22152;
      8'd201:   return 15'd22213;
      default:  return 15'd22274;
    endcase
  endfunction

  // The four shapes of a pulse, from step 0 at the left
  function automatic logic duty(logic [1:0] shape, logic [2:0] step);
    unique case (shape)
      2'd0:    return (step == 3'd1);
      2'd1:    return (step inside {3'd1, 3'd2});
      2'd2:    return (step inside {[3'd1:3'd4]});
      default: return !(step inside {3'd1, 3'd2});
    endcase
  endfunction

  //////////////
  // Sequence //
  //////////////

  // The clocks after tick_i: the pulse channels, which see a new period at once, and two for the mix.
  logic [2:0] step_q;
  logic       odd_q;
  logic       quarter, half;

  assign idle_o = (step_q == '0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      step_q <= '0;
      odd_q  <= 1'b0;
    end else begin
      step_q <= {step_q[1:0], tick_i};
      if (tick_i) odd_q <= ~odd_q;
    end
  end

  // The timer that clocks envelopes, lengths and sweeps
  logic        five_q, inhibit_q, frame_irq_q;
  logic [15:0] frame_q, frame_next;
  logic [2:0]  frame_reset_q;
  logic        restart;

  assign frame_next = frame_q + 16'd1;
  assign restart    = (frame_reset_q == 3'd1);

  always_comb begin
    quarter = 1'b0;
    half    = 1'b0;
    if (tick_i) begin
      if (restart) begin
        quarter = five_q;
        half    = five_q;
      end else begin
        half    = (frame_next == 16'd14913) | (frame_next == (five_q ? 16'd37281 : 16'd29829));
        quarter = half | (frame_next == 16'd7457) | (frame_next == 16'd22371);
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      five_q        <= 1'b0;
      inhibit_q     <= 1'b0;
      frame_irq_q   <= 1'b0;
      frame_q       <= '0;
      frame_reset_q <= '0;
    end else begin
      if (tick_i) begin
        if (frame_reset_q != '0) frame_reset_q <= frame_reset_q - 3'd1;
        frame_q <= frame_next;
        if (!restart && !five_q && !inhibit_q && frame_next inside {[16'd29828:16'd29830]}) begin
          frame_irq_q <= 1'b1;
        end
        if (restart || frame_next >= (five_q ? 16'd37282 : 16'd29830)) frame_q <= '0;
      end
      if (status_re_i) frame_irq_q <= 1'b0;
      if (reg_we_i && reg_addr_i == 5'h17) begin
        five_q        <= reg_wdata_i[7];
        inhibit_q     <= reg_wdata_i[6];
        frame_reset_q <= odd_q ? 3'd4 : 3'd3;
        if (reg_wdata_i[6]) frame_irq_q <= 1'b0;
      end
    end
  end

  ///////////////
  // Envelopes //
  ///////////////

  // 0 and 1 are the pulse channels, 2 is the noise.
  logic [2:0][5:0] env_reg_q;           // loop and hold the length, constant, volume or period
  logic [2:0]      env_start_q;
  logic [2:0][3:0] env_divider_q, env_decay_q, volume;
  logic [3:0]      enable_q;            // of the four channels with a length
  logic [3:0][7:0] length_q;            // 2 is the triangle, 3 the noise
  logic [3:0]      length_hold;
  logic            tri_control_q;

  assign length_hold = {env_reg_q[2][5], tri_control_q, env_reg_q[1][5], env_reg_q[0][5]};

  for (genvar i = 0; i < 3; i++) begin : gen_envelope
    localparam logic [2:0] Channel = (i == 2) ? 3'd3 : 3'(i);

    assign volume[i] = env_reg_q[i][4] ? env_reg_q[i][3:0] : env_decay_q[i];

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        env_reg_q[i]     <= '0;
        env_start_q[i]   <= 1'b0;
        env_divider_q[i] <= '0;
        env_decay_q[i]   <= '0;
      end else begin
        if (quarter) begin
          env_start_q[i] <= 1'b0;
          if (env_start_q[i]) begin
            env_decay_q[i]   <= 4'd15;
            env_divider_q[i] <= env_reg_q[i][3:0];
          end else if (env_divider_q[i] == '0) begin
            env_divider_q[i] <= env_reg_q[i][3:0];
            if (env_decay_q[i] != '0) env_decay_q[i] <= env_decay_q[i] - 4'd1;
            else if (env_reg_q[i][5]) env_decay_q[i] <= 4'd15;
          end else begin
            env_divider_q[i] <= env_divider_q[i] - 4'd1;
          end
        end
        if (reg_we_i && reg_addr_i == {Channel, 2'd0}) env_reg_q[i] <= reg_wdata_i[5:0];
        if (reg_we_i && reg_addr_i == {Channel, 2'd3}) env_start_q[i] <= 1'b1;
      end
    end
  end

  for (genvar i = 0; i < 4; i++) begin : gen_length
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        length_q[i] <= '0;
        enable_q[i] <= 1'b0;
      end else begin
        if (half && length_q[i] != '0 && !length_hold[i]) length_q[i] <= length_q[i] - 8'd1;
        if (reg_we_i && reg_addr_i == {3'(i), 2'd3} && enable_q[i]) begin
          length_q[i] <= length_of(reg_wdata_i[7:3]);
        end
        if (reg_we_i && reg_addr_i == 5'h15) begin
          enable_q[i] <= reg_wdata_i[i];
          if (!reg_wdata_i[i]) length_q[i] <= '0;
        end
      end
    end
  end

  ////////////////////
  // Pulse channels //
  ////////////////////

  logic [1:0][3:0] pulse;

  for (genvar i = 0; i < 2; i++) begin : gen_pulse
    logic [1:0]  shape_q;
    logic [7:0]  sweep_q;
    logic [2:0]  sweep_div_q, place_q;
    logic        sweep_reload_q, muted;
    logic [10:0] period_q, timer_q, delta;
    logic [11:0] target, down;

    assign delta  = period_q >> sweep_q[2:0];
    assign down   = {1'b0, delta} + ((i == 0) ? 12'd1 : 12'd0);
    always_comb begin
      if (!sweep_q[3]) target = {1'b0, period_q} + {1'b0, delta};
      else if (down > {1'b0, period_q}) target = '0;
      else target = {1'b0, period_q} - down;
    end
    assign muted    = (period_q < 11'd8) | target[11];
    assign pulse[i] = (length_q[i] != '0 && !muted && duty(shape_q, place_q)) ? volume[i] : '0;

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        shape_q        <= '0;
        sweep_q        <= '0;
        sweep_div_q    <= '0;
        sweep_reload_q <= 1'b0;
        period_q       <= '0;
        timer_q        <= '0;
        place_q        <= '0;
      end else begin
        if (half) begin
          if (sweep_div_q == '0 && sweep_q[7] && sweep_q[2:0] != '0 && !muted) begin
            period_q <= target[10:0];
          end
          if (sweep_div_q == '0 || sweep_reload_q) begin
            sweep_div_q    <= sweep_q[6:4];
            sweep_reload_q <= 1'b0;
          end else begin
            sweep_div_q <= sweep_div_q - 3'd1;
          end
        end
        if (step_q[0] && odd_q) begin
          timer_q <= (timer_q == '0) ? period_q : timer_q - 11'd1;
          if (timer_q == '0) place_q <= place_q + 3'd1;
        end
        if (reg_we_i && reg_addr_i[4:2] == 3'(i)) begin
          unique case (reg_addr_i[1:0])
            2'd0: shape_q <= reg_wdata_i[7:6];
            2'd1: begin
              sweep_q        <= reg_wdata_i;
              sweep_reload_q <= 1'b1;
            end
            2'd2: period_q[7:0] <= reg_wdata_i;
            default: begin
              period_q[10:8] <= reg_wdata_i[2:0];
              place_q        <= '0;
            end
          endcase
        end
      end
    end
  end

  ////////////////////////
  // Triangle and noise //
  ////////////////////////

  logic [6:0]  linear_load_q, linear_q;
  logic        linear_reload_q;
  logic [10:0] tri_period_q, tri_timer_q;
  logic [4:0]  tri_step_q;
  logic [3:0]  triangle, noise;
  logic        noise_mode_q;
  logic [3:0]  noise_rate_q;
  logic [11:0] noise_timer_q;
  logic [14:0] lfsr_q;

  assign triangle = tri_step_q[3:0] ^ {4{~tri_step_q[4]}};
  assign noise    = (length_q[3] != '0 && !lfsr_q[0]) ? volume[2] : '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tri_control_q   <= 1'b0;
      linear_load_q   <= '0;
      linear_q        <= '0;
      linear_reload_q <= 1'b0;
      tri_period_q    <= '0;
      tri_timer_q     <= '0;
      tri_step_q      <= '0;
      noise_mode_q    <= 1'b0;
      noise_rate_q    <= '0;
      noise_timer_q   <= '0;
      lfsr_q          <= 15'd1;
    end else begin
      if (tick_i) begin
        tri_timer_q <= (tri_timer_q == '0) ? tri_period_q : tri_timer_q - 11'd1;
        if (tri_timer_q == '0 && length_q[2] != '0 && linear_q != '0) begin
          tri_step_q <= tri_step_q + 5'd1;
        end
        noise_timer_q <= noise_timer_q - 12'd1;
        if (noise_timer_q == '0) begin
          noise_timer_q <= noise_period(noise_rate_q) - 12'd1;
          lfsr_q        <= {lfsr_q[0] ^ (noise_mode_q ? lfsr_q[6] : lfsr_q[1]), lfsr_q[14:1]};
        end
      end
      if (quarter) begin
        if (linear_reload_q) linear_q <= linear_load_q;
        else if (linear_q != '0) linear_q <= linear_q - 7'd1;
        if (!tri_control_q) linear_reload_q <= 1'b0;
      end
      if (reg_we_i) begin
        unique case (reg_addr_i)
          5'h08: {tri_control_q, linear_load_q} <= reg_wdata_i;
          5'h0A: tri_period_q[7:0] <= reg_wdata_i;
          5'h0B: begin
            tri_period_q[10:8] <= reg_wdata_i[2:0];
            linear_reload_q    <= 1'b1;
          end
          5'h0E: {noise_mode_q, noise_rate_q} <= {reg_wdata_i[7], reg_wdata_i[3:0]};
          default: ;
        endcase
      end
    end
  end

  /////////////
  // Samples //
  /////////////

  logic        dmc_irq_on_q, dmc_loop_q, dmc_irq_q, buffer_full_q, silent_q;
  logic [3:0]  dmc_rate_q;
  logic [8:0]  dmc_timer_q;
  logic [6:0]  level_q;
  logic [7:0]  start_q, size_q, buffer_q, shift_q;
  logic [15:0] addr_q;
  logic [11:0] left_q;
  logic [2:0]  bits_q;                       // still to play, or 0 for 8

  assign dmc_wants_o = ~buffer_full_q & (left_q != '0);
  assign dmc_addr_o  = addr_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dmc_irq_on_q  <= 1'b0;
      dmc_loop_q    <= 1'b0;
      dmc_irq_q     <= 1'b0;
      dmc_rate_q    <= '0;
      dmc_timer_q   <= '0;
      level_q       <= '0;
      start_q       <= '0;
      size_q        <= '0;
      addr_q        <= 16'hC000;
      left_q        <= '0;
      buffer_q      <= '0;
      buffer_full_q <= 1'b0;
      shift_q       <= '0;
      bits_q        <= '0;
      silent_q      <= 1'b1;
    end else begin
      if (tick_i) begin
        dmc_timer_q <= dmc_timer_q - 9'd1;
        if (dmc_timer_q == '0) begin
          dmc_timer_q <= dmc_period(dmc_rate_q) - 9'd1;
          if (!silent_q) begin
            if (shift_q[0] && level_q <= 7'd125) level_q <= level_q + 7'd2;
            if (!shift_q[0] && level_q >= 7'd2) level_q <= level_q - 7'd2;
          end
          shift_q <= {1'b0, shift_q[7:1]};
          bits_q  <= bits_q - 3'd1;
          if (bits_q == 3'd1) begin
            silent_q      <= ~buffer_full_q;
            buffer_full_q <= 1'b0;
            if (buffer_full_q) shift_q <= buffer_q;
          end
        end
      end
      if (dmc_fill_i) begin
        buffer_q      <= dmc_data_i;
        buffer_full_q <= 1'b1;
        addr_q        <= (addr_q == '1) ? 16'h8000 : addr_q + 16'd1;
        left_q        <= left_q - 12'd1;
        if (left_q == 12'd1) begin
          if (dmc_loop_q) begin
            addr_q <= {2'b11, start_q, 6'd0};
            left_q <= {size_q, 4'd1};
          end else if (dmc_irq_on_q) begin
            dmc_irq_q <= 1'b1;
          end
        end
      end
      if (reg_we_i) begin
        unique case (reg_addr_i)
          5'h10: begin
            {dmc_irq_on_q, dmc_loop_q, dmc_rate_q} <= {reg_wdata_i[7:6], reg_wdata_i[3:0]};
            if (!reg_wdata_i[7]) dmc_irq_q <= 1'b0;
          end
          5'h11: level_q <= reg_wdata_i[6:0];
          5'h12: start_q <= reg_wdata_i;
          5'h13: size_q  <= reg_wdata_i;
          5'h15: begin
            dmc_irq_q <= 1'b0;
            if (!reg_wdata_i[4]) begin
              left_q <= '0;
            end else if (left_q == '0) begin
              addr_q <= {2'b11, start_q, 6'd0};
              left_q <= {size_q, 4'd1};
            end
          end
          default: ;
        endcase
      end
    end
  end

  /////////
  // Mix //
  /////////

  logic [4:0] pulses_q;
  logic [7:0] others_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pulses_q <= '0;
      others_q <= '0;
      audio_o  <= '0;
    end else begin
      if (step_q[1]) begin
        pulses_q <= {1'b0, pulse[0]} + {1'b0, pulse[1]};
        others_q <= {3'd0, triangle, 1'b0} + {4'd0, triangle} + {3'd0, noise, 1'b0} +
                    {1'b0, level_q};
      end
      if (step_q[2] && odd_q) audio_o <= pulse_mix(pulses_q) + other_mix(others_q);
    end
  end

  assign irq_o    = frame_irq_q | dmc_irq_q;
  assign status_o = {dmc_irq_q, frame_irq_q, 1'b0, left_q != '0,
                     length_q[3] != '0, length_q[2] != '0,
                     length_q[1] != '0, length_q[0] != '0};

endmodule
