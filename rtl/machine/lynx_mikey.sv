// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Atari Lynx: the timers, sound channels, interrupts and picture of Mikey, and the machine's time.
//
// Time is a count of the original's 16 MHz clock, and only moves when the core asks for it with adv_valid_i.
// Everything that is due in between happens in order before busy_o falls. Up to 8 ticks pass in each of our
// clocks while no timer is due.
//
// Each timer keeps the tick at which it will next borrow, instead of counting down.

module lynx_mikey (
  input  logic               clk_i,
  input  logic               rst_ni,

  input  logic               adv_valid_i,
  input  logic [23:0]        adv_ticks_i,
  output logic               busy_o,
  output logic [2:0]         stolen_o,       // ticks that the picture's DMA adds to this request

  // Registers. Only used while busy_o is 0.
  input  logic               reg_we_i,
  input  logic [7:0]         reg_addr_i,
  input  logic [7:0]         reg_wdata_i,
  output logic [7:0]         reg_rdata_o,
  output logic               irq_o,

  // Reads of the picture. Hold until ready, with the data in the same clock.
  output logic               mem_valid_o,
  output logic [15:0]        mem_addr_o,
  input  logic               mem_ready_i,
  input  logic [7:0]         mem_rdata_i,

  // One pixel at a time: 4 bits each of red, green and blue
  output logic               pix_valid_o,
  output logic [6:0]         pix_y_o,
  output logic [7:0]         pix_x_o,
  output logic [11:0]        pix_rgb_o,
  input  logic               pix_ready_i,
  output logic               frame_o,        // a vertical blanking starts

  output logic [3:0]         passed_o,       // ticks that pass in this clock, with this sound
  output logic signed [10:0] audio_l_o,
  output logic signed [10:0] audio_r_o
);

  localparam int unsigned NumTimers = 12;
  localparam int unsigned TimeWidth = 19;    // twice the longest period

  typedef struct packed {
    logic [7:0] backup;
    logic [7:0] ctl;                         // bit 6 is always 0
    logic [7:0] count;                       // while the timer does not run by itself
    logic       done;
    logic       last_clock;
    logic       borrow_in;
    logic       borrow_out;
  } timer_t;

  typedef enum logic [2:0] {StClear, StIdle, StAdvance, StLine, StPixelA, StPixelB, StMix} state_e;

  state_e                state_q;
  logic [TimeWidth-1:0]  now_q;
  logic [23:0]           left_q;             // ticks still to go
  logic [23:0]           debt_q;             // ticks that the DMA still has to steal
  logic [3:0]            index_q;
  logic                  cascade_q;          // timer index_q also borrows, now
  logic                  chain_q;            // cascade_q, for after a line or a mix

  /////////////////
  // Timer state //
  /////////////////

  timer_t                timers [NumTimers];
  timer_t                t_rd, t_wr;
  logic                  t_we;
  logic [3:0]            t_idx;

  logic [NumTimers-1:0]  active_q;           // runs by itself
  logic [NumTimers-1:0]  linked_q;           // counts the borrows of another one
  logic [TimeWidth-1:0]  exp_q [NumTimers];

  logic [NumTimers-1:0]  due, soon;
  logic [3:0]            due_idx;

  always_comb begin
    for (int unsigned i = 0; i < NumTimers; i++) begin
      due[i]  = active_q[i] & (exp_q[i] == now_q);
      soon[i] = active_q[i] & (exp_q[i][TimeWidth-1:3] == now_q[TimeWidth-1:3]) &
                (exp_q[i][2:0] > now_q[2:0]);
    end
    due_idx = '0;
    for (int unsigned i = NumTimers; i > 0; i--) begin
      if (due[i-1]) due_idx = 4'(i - 1);
    end
  end

  function automatic logic [3:0] next_timer(logic [3:0] i);
    unique case (i)
      4'd0:       return 4'd2;
      4'd1:       return 4'd3;
      4'd2:       return 4'd4;
      4'd3:       return 4'd5;
      4'd5:       return 4'd7;
      4'd7:       return 4'd8;
      4'd8:       return 4'd9;
      4'd9:       return 4'd10;
      4'd10:      return 4'd11;
      4'd11:      return 4'd1;
      default:    return 4'd15;              // 4 and 6: none
    endcase
  endfunction

  // Register addresses: timers 0 to 7 at 0x00 with 4 bytes each, sound channels at 0x20 with 8 bytes each
  logic                  sel_timer, is_audio;
  logic [3:0]            reg_idx;
  logic [2:0]            field;              // 4 backup, 5 control, 6 count, 7 flags

  assign sel_timer = (reg_addr_i[7:6] == 2'b00);
  assign is_audio  = reg_addr_i[5];
  assign reg_idx   = is_audio ? {2'b10, reg_addr_i[4:3]} : {1'b0, reg_addr_i[4:2]};
  assign field     = is_audio ? reg_addr_i[2:0] : {1'b1, reg_addr_i[1:0]};

  logic borrow;
  assign borrow = (state_q == StAdvance) & (cascade_q | (due != '0));

  always_comb begin
    if (state_q == StAdvance) t_idx = cascade_q ? index_q : due_idx;
    else t_idx = (state_q == StClear) ? index_q : reg_idx;
  end

  assign t_rd = timers[t_idx];

  // Time left, and with it the count of a timer that runs by itself
  logic [TimeWidth-1:0]  left;
  logic [TimeWidth-1:0]  phase_mask;
  logic [7:0]            count_now;

  assign left = exp_q[t_idx] - now_q - TimeWidth'(1);

  always_comb begin
    unique case (t_rd.ctl[2:0])
      3'd0:    count_now = left[11:4];
      3'd1:    count_now = left[12:5];
      3'd2:    count_now = left[13:6];
      3'd3:    count_now = left[14:7];
      3'd4:    count_now = left[15:8];
      3'd5:    count_now = left[16:9];
      default: count_now = left[17:10];
    endcase
    if (!active_q[t_idx]) count_now = t_rd.count;
    phase_mask = (TimeWidth'(16) << t_rd.ctl[2:0]) - TimeWidth'(1);
  end

  logic keep_phase, set_exp, counting;

  always_comb begin
    t_wr       = t_rd;
    t_we       = 1'b0;
    keep_phase = 1'b0;
    set_exp    = 1'b0;
    if (state_q == StClear) begin
      t_wr = '0;
      t_we = 1'b1;
    end else if (borrow) begin
      t_we            = 1'b1;
      set_exp         = 1'b1;
      t_wr.borrow_in  = 1'b1;
      t_wr.borrow_out = 1'b1;
      t_wr.count      = t_rd.ctl[4] ? t_rd.backup : 8'd0;
      if (!t_rd.ctl[4] || !t_idx[3]) t_wr.done = 1'b1;
      // A timer that is only counted down by another one
      if (cascade_q && t_rd.count != '0) begin
        t_wr       = t_rd;
        t_wr.count = t_rd.count - 8'd1;
      end
    end else if (reg_we_i && sel_timer && field[2]) begin
      t_we       = 1'b1;
      t_wr.count = count_now;
      unique case (field[1:0])
        2'd0: begin
          t_wr.backup = reg_wdata_i;
          set_exp     = is_audio & (t_rd.backup == '0) & (reg_wdata_i != '0);
        end
        2'd1: begin
          t_wr.ctl = reg_wdata_i & 8'hBF;
          if (reg_wdata_i[6]) t_wr.done = 1'b0;
          set_exp  = 1'b1;
        end
        2'd2: begin
          t_wr.count = reg_wdata_i;
          keep_phase = active_q[t_idx];
          set_exp    = 1'b1;
        end
        default: begin
          {t_wr.done, t_wr.last_clock, t_wr.borrow_in, t_wr.borrow_out} = reg_wdata_i[3:0];
          set_exp = ~active_q[t_idx];
        end
      endcase
    end
  end

  assign counting = t_wr.ctl[3] & (t_wr.ctl[4] | ~t_wr.done);

  logic [TimeWidth-1:0] exp_new;
  assign exp_new = now_q + (TimeWidth'({t_wr.count, 4'd0}) << t_wr.ctl[2:0]) +
                   (keep_phase ? ((left & phase_mask) + TimeWidth'(1))
                               : (TimeWidth'(16) << t_wr.ctl[2:0]));

  always_ff @(posedge clk_i) begin
    if (t_we) timers[t_idx] <= t_wr;
    if (t_we && set_exp) exp_q[t_idx] <= exp_new;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q <= '0;
      linked_q <= '0;
    end else if (t_we) begin
      active_q[t_idx] <= counting & (t_wr.ctl[2:0] != 3'd7);
      linked_q[t_idx] <= counting & (t_wr.ctl[2:0] == 3'd7);
    end
  end

  // What the borrow of this timer leads to
  logic       fired, goes_on;
  logic [3:0] next_idx;
  assign fired    = borrow & ~(cascade_q & (t_rd.count != '0));
  assign next_idx = next_timer(t_idx);

  always_comb begin
    goes_on = 1'b0;
    for (int unsigned i = 0; i < NumTimers; i++) begin
      if (next_idx == 4'(i)) goes_on = linked_q[i];
    end
  end

  /////////////
  // Picture //
  /////////////

  logic [7:0]  line_q, dispctl_q, t2_backup_q;
  logic [6:0]  dma_lines_q, y_q, col_q;
  logic [15:0] dispadr_q, dma_addr_q, dma_addr;
  logic [6:0]  dma_lines;
  logic [3:0]  second_q;                     // the second pixel of a byte
  logic        hbl, draw, flip;

  assign flip = dispctl_q[1];
  assign hbl  = fired & (t_idx == 4'd0);

  // The address is taken three lines after the start of the blanking.
  always_comb begin
    dma_addr  = dma_addr_q;
    dma_lines = dma_lines_q;
    if (line_q == t2_backup_q - 8'd3) begin
      dma_addr  = {dispadr_q[15:2], {2{flip}}};
      dma_lines = 7'd102;
    end
  end

  assign draw = hbl & (dma_lines != '0) & dispctl_q[0];

  logic [15:0] pens [16];                    // {green register, blue and red register}
  logic [3:0]  pen_idx, first;
  logic [15:0] pen;

  assign first       = flip ? mem_rdata_i[3:0] : mem_rdata_i[7:4];
  assign pen_idx     = (state_q == StIdle) ? reg_addr_i[3:0] : second_q;
  assign pen         = pens[pen_idx];
  assign mem_valid_o = (state_q == StLine);
  assign mem_addr_o  = dma_addr_q;
  assign pix_valid_o = (state_q == StPixelA) | (state_q == StPixelB);
  assign pix_y_o     = y_q;
  assign pix_x_o     = {col_q, state_q == StPixelB};
  assign pix_rgb_o   = {pen[3:0], pen[11:8], pen[7:4]};

  always_ff @(posedge clk_i) begin
    if (reg_we_i && reg_addr_i[7:4] == 4'hA) pens[pen_idx][15:8] <= reg_wdata_i;
    if (reg_we_i && reg_addr_i[7:4] == 4'hB) pens[pen_idx][7:0]  <= reg_wdata_i;
  end

  logic [3:0] third_q;                       // waits while the first pixel is shown

  ///////////
  // Sound //
  ///////////

  logic signed [7:0] volume_q [4];
  logic signed [7:0] output_q [4];
  logic [7:0]        feedback_q [4];
  logic [11:0]       lfsr_q [4];
  logic [7:0]        atten_q [4];
  logic [7:0]        pan_q, stereo_q;
  logic [1:0]        ch;

  assign ch = t_idx[1:0];

  logic [11:0]       lfsr, lfsr_next, taps;
  logic signed [7:0] vol, out, out_next;
  logic signed [9:0] out_sum;

  assign lfsr = lfsr_q[ch];
  assign vol  = volume_q[ch];
  assign out  = output_q[ch];
  assign taps = {feedback_q[ch][7:6], 2'b00, t_rd.ctl[7], 1'b0, feedback_q[ch][5:0]};

  always_comb begin
    lfsr_next = lfsr;
    if (t_rd.backup != '0 || t_rd.ctl[2:0] == 3'd7) begin
      lfsr_next = {lfsr[10:0], ~(^(lfsr & taps))};
    end
    out_sum = lfsr_next[0] ? (10'(out) + 10'(vol)) : (10'(out) - 10'(vol));
    if (!t_rd.ctl[5]) out_next = lfsr_next[0] ? vol : -vol;
    else if (out_sum > 10'sd127) out_next = 8'sd127;
    else if (out_sum < -10'sd128) out_next = -8'sd128;
    else out_next = out_sum[7:0];
  end

  logic sound_fired, sound_changed, mix_write;
  assign sound_fired   = fired & t_idx[3];
  assign sound_changed = sound_fired & (out_next != out);
  assign mix_write     = reg_we_i & ((sel_timer & is_audio & (field == 3'd2)) |
                                     (reg_addr_i[7:4] inside {4'h4, 4'h5}));

  // The outputs are added up one after the other. Time waits for that.
  logic [2:0]         mix_q;
  logic signed [10:0] sum_l_q, sum_r_q, part_l, part_r;

  function automatic logic signed [10:0] scaled(logic signed [7:0] o, logic [3:0] a, logic on);
    logic signed [12:0] p;
    p = 13'(o) * 13'({1'b0, a});
    if (p < 0) p = p + 13'sd15;              // towards 0
    return on ? 11'(p >>> 4) : 11'(o);
  endfunction

  assign part_l = scaled(output_q[mix_q[1:0]], atten_q[mix_q[1:0]][7:4], pan_q[{1'b1, mix_q[1:0]}]);
  assign part_r = scaled(output_q[mix_q[1:0]], atten_q[mix_q[1:0]][3:0], pan_q[{1'b0, mix_q[1:0]}]);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned i = 0; i < 4; i++) begin
        volume_q[i]   <= '0;
        output_q[i]   <= '0;
        feedback_q[i] <= '0;
        lfsr_q[i]     <= '0;
        atten_q[i]    <= 8'hFF;
      end
      pan_q     <= '0;
      stereo_q  <= '0;
      mix_q     <= '0;
      sum_l_q   <= '0;
      sum_r_q   <= '0;
      audio_l_o <= '0;
      audio_r_o <= '0;
    end else begin
      if (sound_fired) begin
        lfsr_q[ch]   <= lfsr_next;
        output_q[ch] <= out_next;
      end
      if (reg_we_i && sel_timer && is_audio) begin
        unique case (field)
          3'd0: volume_q[ch]     <= reg_wdata_i;
          3'd1: feedback_q[ch]   <= reg_wdata_i;
          3'd2: output_q[ch]     <= reg_wdata_i;
          3'd3: lfsr_q[ch][7:0]  <= reg_wdata_i;
          3'd7: lfsr_q[ch][11:8] <= reg_wdata_i[7:4];
          default: ;
        endcase
      end
      if (reg_we_i && reg_addr_i[7:2] == 6'b010000) atten_q[reg_addr_i[1:0]] <= reg_wdata_i;
      if (reg_we_i && reg_addr_i == 8'h44) pan_q <= reg_wdata_i;
      if (reg_we_i && reg_addr_i == 8'h50) stereo_q <= reg_wdata_i;

      if (state_q != StMix) begin
        mix_q   <= '0;
        sum_l_q <= '0;
        sum_r_q <= '0;
      end else begin
        mix_q <= mix_q + 3'd1;
        if (mix_q[2]) begin
          audio_l_o <= sum_l_q;
          audio_r_o <= sum_r_q;
        end else begin
          if (!stereo_q[{1'b1, mix_q[1:0]}]) sum_l_q <= sum_l_q + part_l;
          if (!stereo_q[{1'b0, mix_q[1:0]}]) sum_r_q <= sum_r_q + part_r;
        end
      end
    end
  end

  //////////
  // Time //
  //////////

  logic [1:0]  steal;
  logic [3:0]  to_group;
  logic [23:0] step;
  logic        idle_step;

  assign steal     = (debt_q > 24'd2) ? 2'd2 : debt_q[1:0];
  assign stolen_o  = {1'b0, steal};
  assign to_group  = 4'd8 - {1'b0, now_q[2:0]};
  assign idle_step = (state_q == StAdvance) & ~borrow;
  assign busy_o    = (state_q != StIdle);
  assign passed_o  = (idle_step & (left_q != '0)) ? step[3:0] : 4'd0;

  always_comb begin
    if (soon != '0) step = 24'd1;
    else step = (left_q < 24'(to_group)) ? left_q : 24'(to_group);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= StClear;
      now_q       <= '0;
      left_q      <= '0;
      debt_q      <= '0;
      index_q     <= '0;
      cascade_q   <= 1'b0;
      chain_q     <= 1'b0;
      line_q      <= '0;
      dma_lines_q <= '0;
      dma_addr_q  <= '0;
      y_q         <= '0;
      col_q       <= '0;
      second_q    <= '0;
      third_q     <= '0;
      frame_o     <= 1'b0;
    end else begin
      frame_o <= 1'b0;
      unique case (state_q)
        StClear: begin
          index_q <= index_q + 4'd1;
          if (index_q == 4'(NumTimers - 1)) state_q <= StIdle;
        end

        StIdle: begin
          chain_q <= 1'b0;
          if (adv_valid_i) begin
            left_q  <= adv_ticks_i + 24'(steal);
            debt_q  <= debt_q - 24'(steal);
            state_q <= StAdvance;
          end else if (mix_write) begin
            state_q <= StMix;
          end
        end

        StAdvance: begin
          if (borrow) begin
            cascade_q <= fired & goes_on;
            index_q   <= next_idx;
            if (hbl) begin
              dma_addr_q  <= dma_addr;
              dma_lines_q <= (dma_lines == '0) ? 7'd0 : (dma_lines - 7'd1);
              y_q         <= 7'd102 - dma_lines;
              col_q       <= '0;
              if (line_q != '0) line_q <= line_q - 8'd1;
              if (draw) begin
                debt_q    <= debt_q + 24'd720;
                cascade_q <= 1'b0;
                chain_q   <= goes_on;
                state_q   <= StLine;
              end
            end
            if (fired && t_idx == 4'd2) begin
              line_q  <= t_rd.backup;
              frame_o <= 1'b1;
            end
            if (sound_changed) begin
              cascade_q <= 1'b0;
              chain_q   <= goes_on;
              state_q   <= StMix;
            end
          end else if (left_q == '0) begin
            state_q <= StIdle;
          end else if (idle_step) begin
            now_q  <= now_q + TimeWidth'(step);
            left_q <= left_q - step;
          end
        end

        StLine: begin
          if (mem_ready_i) begin
            second_q   <= first;
            third_q    <= flip ? mem_rdata_i[7:4] : mem_rdata_i[3:0];
            dma_addr_q <= flip ? (dma_addr_q - 16'd1) : (dma_addr_q + 16'd1);
            state_q    <= StPixelA;
          end
        end
        StPixelA: begin
          if (pix_ready_i) begin
            second_q <= third_q;
            state_q  <= StPixelB;
          end
        end
        StPixelB: begin
          if (pix_ready_i) begin
            col_q     <= col_q + 7'd1;
            state_q   <= StLine;
            if (col_q == 7'd79) begin
              cascade_q <= chain_q;
              state_q   <= StAdvance;
            end
          end
        end

        StMix: begin
          if (mix_q[2]) begin
            cascade_q <= chain_q;
            // A register write has no time to pass; that ends at once.
            state_q   <= StAdvance;
          end
        end
        default: state_q <= StIdle;
      endcase
    end
  end

  ///////////////////////////////
  // Interrupts and registers  //
  ///////////////////////////////

  logic [7:0] status_q, status_set;
  logic [7:0] iodir_q, iodat_q;
  logic       serial_irq_q;
  logic       rest;

  always_comb begin
    status_set = '0;
    if (fired && !t_idx[3]) begin
      if (t_idx[2:0] == 3'd4) status_set[4] = serial_irq_q;   // always ready to send
      else status_set[t_idx[2:0]] = t_rd.ctl[7];
    end
  end

  assign irq_o = (status_q != '0);
  assign rest  = (line_q == t2_backup_q - 8'd2) | (line_q == t2_backup_q - 8'd3) |
                 (line_q == t2_backup_q - 8'd4);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      status_q     <= '0;
      iodir_q      <= '0;
      iodat_q      <= '0;
      serial_irq_q <= 1'b0;
      dispctl_q    <= '0;
      dispadr_q    <= '0;
      t2_backup_q  <= '0;
    end else begin
      status_q <= status_q | status_set;
      if (reg_we_i) begin
        unique case (reg_addr_i)
          8'h08: t2_backup_q     <= reg_wdata_i;
          8'h80: status_q        <= status_q & ~reg_wdata_i;
          8'h81: status_q        <= status_q | reg_wdata_i;
          8'h8A: iodir_q         <= reg_wdata_i;
          8'h8B: iodat_q         <= reg_wdata_i;
          8'h8C: serial_irq_q    <= reg_wdata_i[7];
          8'h92: dispctl_q       <= reg_wdata_i;
          8'h94: dispadr_q[7:0]  <= reg_wdata_i;
          8'h95: dispadr_q[15:8] <= reg_wdata_i;
          default: ;
        endcase
      end
    end
  end

  logic [3:0] flags;
  assign flags = {t_rd.done, t_rd.last_clock, t_rd.borrow_in, t_rd.borrow_out};

  always_comb begin
    reg_rdata_o = 8'hFF;
    if (sel_timer) begin
      unique case (field)
        3'd0:    reg_rdata_o = vol;
        3'd1:    reg_rdata_o = feedback_q[ch];
        3'd2:    reg_rdata_o = out;
        3'd3:    reg_rdata_o = lfsr[7:0];
        3'd4:    reg_rdata_o = t_rd.backup;
        3'd5:    reg_rdata_o = t_rd.ctl;
        3'd6:    reg_rdata_o = count_now;
        default: reg_rdata_o = {is_audio ? lfsr[11:8] : 4'd0, flags};
      endcase
    end else begin
      unique casez (reg_addr_i)
        8'b0100_00??: reg_rdata_o = atten_q[reg_addr_i[1:0]];
        8'h44:        reg_rdata_o = pan_q;
        8'h50:        reg_rdata_o = stereo_q;
        8'h80, 8'h81: reg_rdata_o = status_q;
        8'h88:        reg_rdata_o = 8'h01;
        8'h8A:        reg_rdata_o = iodir_q;
        8'h8B:        reg_rdata_o = {3'd0, iodat_q[4], iodir_q[3] & ~(iodat_q[3] & rest),
                                     iodir_q[2:1] & iodat_q[2:1], ~iodir_q[0] | iodat_q[0]};
        8'h8C:        reg_rdata_o = 8'hA0;
        8'h8D:        reg_rdata_o = 8'h00;
        8'h92:        reg_rdata_o = dispctl_q;
        8'hA?:        reg_rdata_o = pen[15:8];
        8'hB?:        reg_rdata_o = pen[7:0];
        default:      ;
      endcase
    end
  end

  logic unused;
  assign unused = ^{iodir_q[7:4], iodat_q[7:5], left[18], dispadr_q[1:0]};

endmodule
