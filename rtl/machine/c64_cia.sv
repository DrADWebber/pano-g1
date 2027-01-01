// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The 6526 of the Commodore 64: two ports, two timers, a clock with an alarm, and the interrupts of all of them.
//
// tick_i is one cycle of the machine. An access to the registers follows in a later clock and belongs to the same
// cycle. The interrupt line is a cycle behind its cause, as in the original.
//
// The serial port only knows how long it takes to send a byte: nothing is connected to it.

module c64_cia (
  input  logic       clk_i,
  input  logic       rst_ni,

  input  logic       tick_i,
  input  logic       mains_i,        // 50 times a second, for the clock. Not together with tick_i
  input  logic       flag_i,         // a falling edge on that pin. Not together with tick_i

  input  logic       reg_we_i,
  input  logic       reg_re_i,       // for the registers that change when they are read
  input  logic [3:0] reg_addr_i,
  input  logic [7:0] reg_wdata_i,
  output logic [7:0] reg_rdata_o,

  input  logic [7:0] pa_i,           // 0 where something outside pulls the pin down
  output logic [7:0] pa_o,
  input  logic [7:0] pb_i,
  output logic [7:0] pb_o,
  output logic       irq_o
);

  logic [7:0] pra_q, prb_q, ddra_q, ddrb_q;

  assign pa_o = pra_q | ~ddra_q;
  assign pb_o = prb_q | ~ddrb_q;

  ////////////
  // Timers //
  ////////////

  logic [1:0][15:0] count_q, latch_q;
  logic [1:0][7:0]  ctrl_q;
  logic [1:0][1:0]  pipe_q;          // counts now, and in the next cycle
  logic [1:0]       input_now, counts, under;

  // Timer B counts cycles, nothing (its pin never moves), or the ends of timer A.
  always_comb begin
    input_now[0] = 1'b1;
    unique case (ctrl_q[1][6:5])
      2'd0:    input_now[1] = 1'b1;
      2'd1:    input_now[1] = 1'b0;
      default: input_now[1] = under[0];
    endcase
  end

  for (genvar i = 0; i < 2; i++) begin : gen_timer
    logic we_lo, we_hi, we_ctrl;
    assign we_lo   = reg_we_i & (reg_addr_i == 4'(4 + 2 * i));
    assign we_hi   = reg_we_i & (reg_addr_i == 4'(5 + 2 * i));
    assign we_ctrl = reg_we_i & (reg_addr_i == 4'(14 + i));

    assign counts[i] = tick_i & pipe_q[i][0] & input_now[i];
    assign under[i]  = counts[i] & (count_q[i] == '0);

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        count_q[i] <= '1;
        latch_q[i] <= '1;
        ctrl_q[i]  <= '0;
        pipe_q[i]  <= '0;
      end else begin
        if (tick_i) pipe_q[i] <= {ctrl_q[i][0], pipe_q[i][1]};
        if (counts[i]) count_q[i] <= count_q[i] - 16'd1;
        if (under[i]) begin
          count_q[i] <= latch_q[i];
          if (ctrl_q[i][3]) begin                                // once only
            ctrl_q[i][0] <= 1'b0;
            pipe_q[i]    <= '0;
          end
        end
        if (we_lo) latch_q[i][7:0] <= reg_wdata_i;
        if (we_hi) begin
          latch_q[i][15:8] <= reg_wdata_i;
          if (!ctrl_q[i][0]) count_q[i] <= {reg_wdata_i, latch_q[i][7:0]};
        end
        if (we_ctrl) begin
          ctrl_q[i] <= {reg_wdata_i[7:5], 1'b0, reg_wdata_i[3:0]};
          if (reg_wdata_i[4]) count_q[i] <= latch_q[i];
          if (!reg_wdata_i[0]) pipe_q[i][1] <= 1'b0;             // a count on its way still happens
          else if (!ctrl_q[i][0]) pipe_q[i] <= 2'b10;
        end
      end
    end
  end

  ///////////
  // Clock //
  ///////////

  // Tenths, seconds, minutes, hours with PM in bit 7
  logic [3:0][7:0] time_q, time_d, alarm_q, latched_q;
  logic            frozen_q, stopped_q, tenth;
  logic [2:0]      pulses_q;

  function automatic logic [7:0] bcd_inc(logic [7:0] v);
    return (v[3:0] >= 4'd9) ? {v[7:4] + 4'd1, 4'd0} : v + 8'd1;
  endfunction

  assign tenth = mains_i & (pulses_q >= (ctrl_q[0][7] ? 3'd4 : 3'd5));

  always_comb begin
    logic carry;
    time_d      = time_q;
    time_d[0]   = {4'd0, time_q[0][3:0] + 4'd1};
    carry       = (time_d[0] >= 8'd10);
    if (carry) time_d[0] = '0;
    for (int unsigned i = 1; i < 3; i++) begin
      if (carry) begin
        time_d[i] = bcd_inc(time_q[i]);
        carry     = (time_d[i] >= 8'h60);
        if (carry) time_d[i] = '0;
      end
    end
    if (carry) begin
      unique case (time_q[3][4:0])
        5'h11:   time_d[3] = {~time_q[3][7], 7'h12};
        5'h12:   time_d[3] = {time_q[3][7], 7'h01};
        default: time_d[3] = bcd_inc({3'd0, time_q[3][4:0]}) | {time_q[3][7], 7'd0};
      endcase
    end
  end

  logic clock_we, clock_re;
  assign clock_we = reg_we_i & (reg_addr_i[3:2] == 2'b10);
  assign clock_re = reg_re_i & (reg_addr_i[3:2] == 2'b10);

  function automatic logic [7:0] clock_bits(logic [1:0] at);
    unique case (at)
      2'd0:    return 8'h0F;
      2'd3:    return 8'h9F;
      default: return 8'h7F;
    endcase
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      time_q    <= {8'h01, 24'd0};
      alarm_q   <= '0;
      latched_q <= '0;
      frozen_q  <= 1'b0;
      stopped_q <= 1'b0;
      pulses_q  <= '0;
    end else begin
      if (mains_i) pulses_q <= tenth ? 3'd0 : pulses_q + 3'd1;
      if (tenth && !stopped_q) time_q <= time_d;
      if (clock_re) begin
        // Reading the hours holds what the reader sees until the tenths have been read.
        if (reg_addr_i[1:0] == 2'd3) begin
          frozen_q <= 1'b1;
          if (!frozen_q) latched_q <= time_q;
        end else if (reg_addr_i[1:0] == 2'd0) begin
          frozen_q <= 1'b0;
        end
      end
      if (clock_we) begin
        for (int unsigned i = 0; i < 4; i++) begin
          if (reg_addr_i[1:0] == 2'(i)) begin
            if (ctrl_q[1][7]) alarm_q[i] <= reg_wdata_i & clock_bits(2'(i));
            else time_q[i] <= reg_wdata_i & clock_bits(2'(i));
          end
        end
        if (!ctrl_q[1][7]) begin
          if (reg_addr_i[1:0] == 2'd3) begin
            stopped_q <= 1'b1;
          end else if (reg_addr_i[1:0] == 2'd0) begin
            stopped_q <= 1'b0;
            pulses_q  <= '0;
          end
        end
      end
    end
  end

  ////////////////////////////////
  // Serial port and interrupts //
  ////////////////////////////////

  logic [7:0] sdr_q;
  logic [4:0] sdr_left_q;            // ends of timer A until the byte is out
  logic       sdr_step;
  logic [4:0] flags_q, flags_new, mask_q;
  logic       line_q, line_next_q;

  assign sdr_step = under[0] & (sdr_left_q != '0) & ctrl_q[0][6];

  assign flags_new[0] = under[0];
  assign flags_new[1] = under[1];
  assign flags_new[2] = tenth & ~stopped_q & (time_d == alarm_q);
  assign flags_new[3] = sdr_step & (sdr_left_q == 5'd1);
  assign flags_new[4] = flag_i;

  assign irq_o = line_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pra_q       <= '0;
      prb_q       <= '0;
      ddra_q      <= '0;
      ddrb_q      <= '0;
      sdr_q       <= '0;
      sdr_left_q  <= '0;
      flags_q     <= '0;
      mask_q      <= '0;
      line_q      <= 1'b0;
      line_next_q <= 1'b0;
    end else begin
      flags_q <= flags_q | flags_new;
      if (sdr_step) sdr_left_q <= sdr_left_q - 5'd1;
      if (tick_i) begin
        line_q      <= line_next_q;
        line_next_q <= |((flags_q | flags_new) & mask_q);
      end
      if (reg_re_i && reg_addr_i == 4'hD) begin
        flags_q     <= '0;
        line_q      <= 1'b0;
        line_next_q <= 1'b0;
      end
      if (reg_we_i) begin
        unique case (reg_addr_i)
          4'h0: pra_q  <= reg_wdata_i;
          4'h1: prb_q  <= reg_wdata_i;
          4'h2: ddra_q <= reg_wdata_i;
          4'h3: ddrb_q <= reg_wdata_i;
          4'hC: begin
            sdr_q <= reg_wdata_i;
            if (ctrl_q[0][6]) sdr_left_q <= 5'd16;
          end
          4'hD: begin
            if (reg_wdata_i[7]) mask_q <= mask_q | reg_wdata_i[4:0];
            else mask_q <= mask_q & ~reg_wdata_i[4:0];
            line_next_q <= reg_wdata_i[7] ? |(flags_q & (mask_q | reg_wdata_i[4:0])) :
                                            |(flags_q & mask_q & ~reg_wdata_i[4:0]);
          end
          default: ;
        endcase
      end
    end
  end

  always_comb begin
    unique case (reg_addr_i)
      4'h0:    reg_rdata_o = pa_o & pa_i;
      4'h1:    reg_rdata_o = pb_o & pb_i;
      4'h2:    reg_rdata_o = ddra_q;
      4'h3:    reg_rdata_o = ddrb_q;
      4'h4:    reg_rdata_o = count_q[0][7:0];
      4'h5:    reg_rdata_o = count_q[0][15:8];
      4'h6:    reg_rdata_o = count_q[1][7:0];
      4'h7:    reg_rdata_o = count_q[1][15:8];
      4'hC:    reg_rdata_o = sdr_q;
      4'hD:    reg_rdata_o = {|(flags_q & mask_q), 2'b00, flags_q};
      4'hE:    reg_rdata_o = ctrl_q[0];
      4'hF:    reg_rdata_o = ctrl_q[1];
      default: reg_rdata_o = frozen_q ? latched_q[reg_addr_i[1:0]] : time_q[reg_addr_i[1:0]];
    endcase
  end

endmodule
