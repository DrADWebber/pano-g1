// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Atari Lynx: Suzy's sprite engine, arithmetic, and joystick.
//
// The original paints while the CPU sleeps. Here the painting takes no time of the machine: ticks_o says how
// long the original needs, at 3 ticks for each access to its memory, and the core lets that time pass
// afterwards. The behaviour is that of the PaintSprites function of the emulator Handy (K. Wilkins), written
// anew from its description.

module lynx_suzy (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        reg_we_i,
  input  logic [7:0]  reg_addr_i,
  input  logic [7:0]  reg_wdata_i,
  output logic [7:0]  reg_rdata_o,

  input  logic [7:0]  joystick_i,     // up, down, left, right, option 1, option 2, B, A
  input  logic [7:0]  switches_i,

  input  logic        start_i,        // paint all sprites, if the registers allow it
  output logic        busy_o,         // painting or calculating
  output logic [23:0] ticks_o,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic        mem_we_o,
  output logic [15:0] mem_addr_o,
  output logic [7:0]  mem_wdata_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i
);

  localparam logic signed [17:0] Width  = 18'sd160;
  localparam logic signed [17:0] Height = 18'sd102;

  typedef enum logic [4:0] {
    StIdle, StNext, StScb, StSetup, StQuad, StLine, StLineRead, StLineGot, StRow, StRowRead,
    StRowGot, StPacket, StCount, StPen, StLiteral, StPixel, StVidWrite, StCollRead, StCollWrite,
    StRowEnd, StLineEnd, StSkipLine, StQuadEnd, StDeposit, StOffRead, StOffWrite
  } state_e;

  state_e state_q;

  logic        we;
  logic [7:0]  wd;
  assign we = reg_we_i;
  assign wd = reg_wdata_i;

  /////////////////////
  // Sprite registers //
  /////////////////////

  // By address / 2
  typedef enum logic [4:0] {
    RTmpAdr = 5'h00, RTiltAcum = 5'h01, RHOff = 5'h02, RVOff = 5'h03, RVidBas = 5'h04,
    RCollBas = 5'h05, RScbNext = 5'h08, RSprdLine = 5'h09, RHPos = 5'h0A,
    RVPos = 5'h0B, RHSiz = 5'h0C, RVSiz = 5'h0D,
    RStretch = 5'h0E, RTilt = 5'h0F, RSprdOff = 5'h10, RCollOff = 5'h12, RVSizAcum = 5'h13,
    RHSizOff = 5'h14, RVSizOff = 5'h15, RScbAdr = 5'h16
  } reg_e;

  logic [15:0] r_q [24];
  logic [7:0]  sprctl0_q, sprctl1_q, sprcoll_q, sprsys_q;
  logic        busen_q, sprgo_q, everon_q;
  logic [3:0]  pens_q [16];

  logic        lit, hflip, vflip, collides;
  logic [2:0]  kind;
  logic [1:0]  depth;
  logic [2:0]  bpp;
  assign lit      = sprctl1_q[7];
  assign depth    = sprctl1_q[5:4];
  assign hflip    = sprctl0_q[5];
  assign vflip    = sprctl0_q[4];
  assign kind     = sprctl0_q[2:0];
  assign bpp      = {1'b0, sprctl0_q[7:6]} + 3'd1;
  assign collides = ~sprcoll_q[5] & ~sprsys_q[5];

  ////////////////
  // Arithmetic //
  ////////////////

  logic [31:0] abcd_q, efgh_q, jklm_q;
  logic [15:0] np_q;
  logic        ab_neg_q, cd_neg_q, mathbit_q;
  logic        mul_q, mul_add_q;
  logic [5:0]  div_q;                 // steps left
  logic [15:0] rem_q;
  logic [31:0] quot_q;
  logic [16:0] rem_next;
  logic        is_signed, ab_neg, cd_neg;
  logic [15:0] ab, cd;
  logic [31:0] product;

  assign is_signed = sprsys_q[7];
  // The chip takes 0 for a negative number and 0x8000 for a positive one.
  assign ab        = {wd, abcd_q[23:16]};
  assign cd        = (reg_addr_i[7:0] == 8'h52) ? {8'd0, wd} : {wd, abcd_q[7:0]};
  assign ab_neg    = is_signed & ((ab == '0) | (ab[15] & (ab[14:0] != '0)));
  assign cd_neg    = is_signed & ((cd == '0) | (cd[15] & (cd[14:0] != '0)));
  assign product   = {16'd0, abcd_q[31:16]} * {16'd0, abcd_q[15:0]};
  assign rem_next  = {rem_q, quot_q[31]} - {1'b0, np_q};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      abcd_q    <= '1;
      efgh_q    <= '1;
      jklm_q    <= '1;
      np_q      <= '1;
      ab_neg_q  <= 1'b0;
      cd_neg_q  <= 1'b0;
      mathbit_q <= 1'b0;
      mul_q     <= 1'b0;
      mul_add_q <= 1'b0;
      div_q     <= '0;
      rem_q     <= '0;
      quot_q    <= '0;
    end else begin
      mul_q     <= 1'b0;
      mul_add_q <= 1'b0;
      if (we) begin
        unique case (reg_addr_i)
          8'h52, 8'h53: begin
            abcd_q[15:0] <= cd_neg ? -cd : cd;
            if (is_signed) cd_neg_q <= cd_neg;
          end
          8'h54: abcd_q[31:16] <= {8'd0, wd};
          8'h55: begin
            abcd_q[31:16] <= ab_neg ? -ab : ab;
            if (is_signed) ab_neg_q <= ab_neg;
            mul_q         <= 1'b1;
            mathbit_q     <= 1'b0;
          end
          8'h56: np_q          <= {8'd0, wd};
          8'h57: np_q[15:8]    <= wd;
          8'h60: efgh_q[15:0]  <= {8'd0, wd};
          8'h61: efgh_q[15:8]  <= wd;
          8'h62: efgh_q[31:16] <= {8'd0, wd};
          8'h63: begin
            efgh_q[31:24] <= wd;
            rem_q         <= '0;
            quot_q        <= {wd, efgh_q[23:0]};
            div_q         <= 6'd33;
          end
          8'h6C: begin
            jklm_q[15:0] <= {8'd0, wd};
            mathbit_q    <= 1'b0;
          end
          8'h6D: jklm_q[15:8]  <= wd;
          8'h6E: jklm_q[31:16] <= {8'd0, wd};
          8'h6F: jklm_q[31:24] <= wd;
          default: ;
        endcase
      end
      if (mul_q) begin
        efgh_q    <= (is_signed && (ab_neg_q != cd_neg_q)) ? -product : product;
        mul_add_q <= sprsys_q[6];
      end
      if (mul_add_q) jklm_q <= jklm_q + efgh_q;
      if (div_q == 6'd1) begin
        abcd_q    <= (np_q == '0) ? '1 : quot_q;
        jklm_q    <= (np_q == '0) ? '0 : {16'd0, rem_q};
        mathbit_q <= (np_q == '0);
      end else if (div_q != '0) begin
        rem_q  <= rem_next[16] ? {rem_q[14:0], quot_q[31]} : rem_next[15:0];
        quot_q <= {quot_q[30:0], ~rem_next[16]};
      end
      if (div_q != '0) div_q <= div_q - 6'd1;
    end
  end

  ///////////////////
  // Sprite engine //
  ///////////////////

  // In places the original's order of steps matters, for example what happens to a register that is read
  // back later. The states follow that order.

  logic [23:0]        ticks_q;
  logic [12:0]        sprites_q;      // limited, in case the chain is a loop
  logic [4:0]         byte_q;         // of the control block
  logic [1:0]         quadrant_q, quad_q;
  logic               last_quad_q;
  logic               superclip_q, ever_on_q;
  logic               vfirst_q, vfirst_ok_q, hfirst_q, hfirst_ok_q;  // of the first quadrant
  logic signed [17:0] voff_q, hoff_q;
  logic [7:0]         rows_q, height_q, off_q, cols_q;
  logic [15:0]        hacc_q;
  logic               on_screen_q;
  logic [3:0]         collision_q;

  // Bits of the current line, the next one at the top
  logic [26:0]        bits_q, bits_in;
  logic [4:0]         have_q;
  logic [10:0]        bits_left_q;
  logic [1:0]         fill_q;         // bytes still to come
  logic               pack_lit_q;
  logic [10:0]        repeat_q;
  logic [3:0]         pixel_q;
  logic [3:0]         taken;
  logic               empty;          // the line has no more bits, so zeros come
  logic               taking, refill;
  logic [2:0]         want;

  logic               vneg, hneg;     // directions: 1 is up or left
  logic [1:0]         modquad;
  logic signed [17:0] hstart, vstart, hpos, vpos;
  logic               left_ok, right_ok, up_ok, down_ok, render, render_q;

  assign vneg    = (quadrant_q[1] ^ quadrant_q[0]) ^ vflip;
  assign hneg    = quadrant_q[1] ^ hflip;
  assign modquad = quadrant_q ^ {hflip, hflip ^ vflip};
  assign hstart  = 18'(signed'(r_q[RHOff]));
  assign vstart  = 18'(signed'(r_q[RVOff]));
  assign hpos    = 18'(signed'(r_q[RHPos]));
  assign vpos    = 18'(signed'(r_q[RVPos]));

  assign left_ok  = (hpos >= hstart) | (hpos <= hstart + Width / 2);
  assign right_ok = (hpos < hstart + Width) | (hpos >= hstart + Width / 2);
  assign up_ok    = (vpos >= vstart) | (vpos <= vstart + Height / 2);
  assign down_ok  = (vpos < vstart + Height) | (vpos >= vstart + Height / 2);

  always_comb begin
    unique case (modquad)
      2'd3:    render = left_ok & down_ok;
      2'd2:    render = left_ok & up_ok;
      2'd1:    render = right_ok & up_ok;
      default: render = right_ok & down_ok;
    endcase
    if (!superclip_q) render = 1'b1;
  end

  function automatic logic signed [17:0] moved(logic signed [17:0] at, logic back);
    return back ? (at - 18'sd1) : (at + 18'sd1);
  endfunction

  logic [15:0] vsum, hsum, vid_addr, coll_addr, coldep;
  logic [15:0] row_offset;
  logic [7:0]  byte_kept_q;
  logic        in_x, in_y, row_out;

  assign vsum       = r_q[RVSizAcum] + r_q[RVSiz];
  assign hsum       = hacc_q + r_q[RHSiz];
  assign in_x       = (hoff_q >= 0) & (hoff_q < Width);
  assign in_y       = (voff_q >= 0) & (voff_q < Height);
  assign row_out    = vneg ? (voff_q < 0) : (voff_q >= Height);
  assign row_offset = {4'd0, voff_q[6:0], 5'd0} + {2'd0, voff_q[6:0], 7'd0};       // x 160
  assign vid_addr   = r_q[RVidBas] + {1'b0, row_offset[15:1]} + 16'(hoff_q[7:1]);
  assign coll_addr  = r_q[RCollBas] + {1'b0, row_offset[15:1]} + 16'(hoff_q[7:1]);
  assign coldep     = r_q[RScbAdr] + r_q[RCollOff];

  // Columns outside the screen are passed at once.
  logic               leaving;        // and will not come back
  logic [17:0]        outside;        // columns until the screen begins
  logic signed [17:0] hoff_jump;
  state_e             after_pixel;

  assign leaving     = hneg ? (hoff_q < 0) : (hoff_q >= Width);
  assign outside     = hneg ? (hoff_q - (Width - 18'sd1)) : -hoff_q;
  assign hoff_jump   = hneg ? (hoff_q - 18'(cols_q)) : (hoff_q + 18'(cols_q));
  assign after_pixel = ((repeat_q != '0) && pack_lit_q) ? StLiteral : StPacket;

  // Which pixels are painted, and which take part in collisions
  logic paint_vid, paint_coll;

  logic reading, writing;
  assign reading = (state_q inside {StScb, StLineRead, StRowRead, StCollRead, StOffRead}) | refill |
                   ((state_q == StPixel) & (cols_q != '0) & in_x & paint_vid);
  assign writing = (state_q inside {StVidWrite, StCollWrite, StDeposit, StOffWrite});

  assign mem_valid_o = reading | writing;
  assign mem_we_o    = writing;

  logic [3:0] nibble, old_nibble;
  assign old_nibble = hoff_q[0] ? byte_kept_q[3:0] : byte_kept_q[7:4];

  always_comb begin
    nibble = pixel_q;
    if (kind == 3'd6) nibble = pixel_q ^ old_nibble;
    if (state_q == StCollWrite) nibble = sprcoll_q[3:0];
  end

  always_comb begin
    mem_wdata_o = byte_kept_q;
    unique case (state_q)
      StPixel, StVidWrite:     mem_addr_o = vid_addr;
      StCollRead, StCollWrite: mem_addr_o = coll_addr;
      StDeposit, StOffRead, StOffWrite: mem_addr_o = coldep;
      default:                 mem_addr_o = r_q[RTmpAdr];
    endcase
    if (state_q == StVidWrite || state_q == StCollWrite) begin
      if (hoff_q[0]) mem_wdata_o[3:0] = nibble;
      else mem_wdata_o[7:4] = nibble;
    end
    if (state_q == StDeposit) mem_wdata_o = {4'd0, collision_q};
    if (state_q == StOffWrite) mem_wdata_o[7] = ~ever_on_q;
  end

  logic zero, is_e, is_f;
  assign zero = (pixel_q == 4'h0);
  assign is_e = (pixel_q == 4'hE);
  assign is_f = (pixel_q == 4'hF);

  always_comb begin
    unique case (kind)
      3'd0:    {paint_vid, paint_coll} = {1'b1, ~is_e};
      3'd1:    {paint_vid, paint_coll} = {1'b1, 1'b0};
      3'd2:    {paint_vid, paint_coll} = {~zero & ~is_e & ~is_f, ~zero & ~is_e};
      3'd3:    {paint_vid, paint_coll} = {~zero & ~is_f, ~zero};
      3'd4:    {paint_vid, paint_coll} = {~zero, ~zero};
      3'd5:    {paint_vid, paint_coll} = {~zero, 1'b0};
      default: {paint_vid, paint_coll} = {~zero, ~zero & ~is_e};
    endcase
    if (!collides) paint_coll = 1'b0;
  end

  // Taking bits from the line
  always_comb begin
    unique case (state_q)
      StPacket:            want = 3'd1;
      StCount:             want = 3'd4;
      StPen, StLiteral:    want = bpp;
      default:             want = 3'd0;
    endcase
    if (state_q == StPacket && (repeat_q != '0 || lit)) want = 3'd0;
  end

  assign empty  = (bits_left_q <= 11'(want));
  assign refill = (want != '0) & ~empty & ((have_q < 5'(want)) | (fill_q != '0));
  assign taking = ~refill;            // the state can go on, with "taken" as its bits

  always_comb begin
    unique case (want)
      3'd1:    taken = {3'd0, bits_q[26]};
      3'd2:    taken = {2'd0, bits_q[26:25]};
      3'd3:    taken = {1'b0, bits_q[26:24]};
      default: taken = bits_q[26:23];
    endcase
    if (empty) taken = '0;
    bits_in = bits_q | ({mem_rdata_i, 19'd0} >> have_q);
  end

  logic [10:0] literals;              // pixels in a literal line
  logic [10:0] line_bits;
  assign line_bits = (off_q == '0) ? 11'd0 : {off_q - 8'd1, 3'd0};
  always_comb begin
    unique case (bpp)
      3'd1:    literals = line_bits;
      3'd2:    literals = {1'b0, line_bits[10:1]};
      3'd3:    literals = 11'((22'(line_bits) * 22'd683) >> 11);
      default: literals = {2'b00, line_bits[10:2]};
    endcase
  end

  // The first of the control block's words that this sprite does not have
  logic        scb_word_last;
  logic [4:0]  scb_next;
  always_comb begin
    scb_next = byte_q + 5'd1;
    if (byte_q == 5'd10 && depth == 2'd0) scb_next = 5'd19;
    if (byte_q == 5'd14 && depth == 2'd1) scb_next = 5'd19;
    if (byte_q == 5'd16 && depth == 2'd2) scb_next = 5'd19;
    scb_word_last = (scb_next == 5'd27) | ((scb_next == 5'd19) & sprctl1_q[3]);
  end

  reg_e scb_reg;
  always_comb begin
    unique case (byte_q)
      5'd3, 5'd4:   scb_reg = RScbNext;
      5'd5, 5'd6:   scb_reg = RSprdLine;
      5'd7, 5'd8:   scb_reg = RHPos;
      5'd9, 5'd10:  scb_reg = RVPos;
      5'd11, 5'd12: scb_reg = RHSiz;
      5'd13, 5'd14: scb_reg = RVSiz;
      5'd15, 5'd16: scb_reg = RStretch;
      default:      scb_reg = RTilt;
    endcase
  end

  logic [2:0] pen_pair;
  assign pen_pair = 3'(byte_q - 5'd19);

  logic [15:0] grow;
  assign grow = 16'(r_q[RStretch] * 16'(height_q));

  assign busy_o  = (state_q != StIdle) | mul_q | mul_add_q | (div_q != '0);
  assign ticks_o = ticks_q;

  logic counted;                      // the depository is free
  assign counted = mem_valid_o & mem_ready_i & ~(state_q inside {StDeposit, StOffRead, StOffWrite});

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StIdle;
      for (int unsigned i = 0; i < 24; i++) begin
        r_q[i] <= (i == 32'(RHSizOff) || i == 32'(RVSizOff)) ? 16'h007F : 16'h0000;
      end
      for (int unsigned i = 0; i < 16; i++) pens_q[i] <= 4'(i);
      {sprctl0_q, sprctl1_q, sprcoll_q, sprsys_q} <= '0;
      {busen_q, sprgo_q, everon_q} <= '0;
      ticks_q     <= '0;
      sprites_q   <= '0;
      byte_q      <= '0;
      quadrant_q  <= '0;
      quad_q      <= '0;
      last_quad_q <= 1'b0;
      superclip_q <= 1'b0;
      render_q    <= 1'b0;
      ever_on_q   <= 1'b0;
      {vfirst_q, vfirst_ok_q, hfirst_q, hfirst_ok_q} <= '0;
      voff_q      <= '0;
      hoff_q      <= '0;
      {rows_q, height_q, off_q, cols_q, hacc_q} <= '0;
      on_screen_q <= 1'b0;
      collision_q <= '0;
      bits_q      <= '0;
      have_q      <= '0;
      bits_left_q <= '0;
      fill_q      <= '0;
      pack_lit_q  <= 1'b0;
      repeat_q    <= '0;
      pixel_q     <= '0;
      byte_kept_q <= '0;
    end else begin
      if (we) begin
        if (reg_addr_i < 8'h30) begin
          // Writing the low byte clears the high one.
          if (reg_addr_i[0]) r_q[reg_addr_i[5:1]][15:8] <= wd;
          else r_q[reg_addr_i[5:1]] <= {8'd0, wd};
        end
        unique case (reg_addr_i)
          8'h80: sprctl0_q <= wd;
          8'h81: sprctl1_q <= wd;
          8'h82: sprcoll_q <= wd;
          8'h90: busen_q   <= wd[0];
          8'h91: {everon_q, sprgo_q} <= {wd[2], wd[0]};
          8'h92: sprsys_q  <= wd;
          default: ;
        endcase
      end

      if (counted) ticks_q <= ticks_q + 24'd3;

      // The line's bits
      if (refill) begin
        if (fill_q == '0) fill_q <= 2'd3;
        if (mem_ready_i) begin
          bits_q        <= bits_in;
          have_q        <= have_q + 5'd8;
          fill_q        <= (fill_q == '0) ? 2'd2 : (fill_q - 2'd1);
          r_q[RTmpAdr]  <= r_q[RTmpAdr] + 16'd1;
        end
      end else if (want != '0 && !empty) begin
        bits_q      <= bits_q << want;
        have_q      <= have_q - 5'(want);
        bits_left_q <= bits_left_q - 11'(want);
      end

      unique case (state_q)
        StIdle: begin
          if (start_i) begin
            ticks_q   <= '0;
            sprites_q <= '0;
            if (busen_q && sprgo_q) state_q <= StNext;
          end
        end

        StNext: begin
          sprites_q <= sprites_q + 13'd1;
          if (r_q[RScbNext][15:8] == '0 || sprites_q[12]) begin
            sprgo_q <= 1'b0;
            state_q <= StIdle;
          end else begin
            r_q[RTmpAdr] <= r_q[RScbNext];
            r_q[RScbAdr] <= r_q[RScbNext];
            byte_q       <= '0;
            collision_q  <= '0;
            state_q      <= StScb;
          end
        end

        StScb: begin
          if (mem_ready_i) begin
            r_q[RTmpAdr] <= r_q[RTmpAdr] + 16'd1;
            byte_q       <= scb_next;
            if (byte_q == 5'd0) sprctl0_q <= mem_rdata_i;
            else if (byte_q == 5'd1) sprctl1_q <= mem_rdata_i;
            else if (byte_q == 5'd2) sprcoll_q <= mem_rdata_i;
            else if (byte_q >= 5'd19) begin
              pens_q[{pen_pair, 1'b0}] <= mem_rdata_i[7:4];
              pens_q[{pen_pair, 1'b1}] <= mem_rdata_i[3:0];
            end else if (byte_q[0]) begin
              r_q[scb_reg][7:0]  <= mem_rdata_i;
            end else begin
              r_q[scb_reg][15:8] <= mem_rdata_i;
            end
            if (byte_q == 5'd4 && sprctl1_q[2]) state_q <= StNext;
            else if (scb_word_last) state_q <= StSetup;
          end
        end

        StSetup: begin
          superclip_q <= (hpos < hstart) | (hpos >= hstart + Width) |
                         (vpos < vstart) | (vpos >= vstart + Height);
          ever_on_q   <= 1'b0;
          vfirst_ok_q <= 1'b0;
          hfirst_ok_q <= 1'b0;
          quad_q      <= '0;
          last_quad_q <= 1'b0;
          unique case (sprctl1_q[1:0])
            2'd0:    quadrant_q <= 2'd0;
            2'd2:    quadrant_q <= 2'd1;
            2'd3:    quadrant_q <= 2'd2;
            default: quadrant_q <= 2'd3;
          endcase
          state_q <= StQuad;
        end

        StQuad: begin
          render_q <= render;
          if (render) begin
            r_q[RTiltAcum] <= '0;
            r_q[RVSizAcum] <= vneg ? 16'd0 : r_q[RVSizOff];
            if (quad_q == '0) begin
              vfirst_q    <= vneg;
              vfirst_ok_q <= 1'b1;
              voff_q      <= vpos - vstart;
            end else if (vfirst_ok_q && vfirst_q == vneg) begin
              voff_q <= vpos - vstart;
            end else begin
              voff_q <= moved(vpos - vstart, vneg);
            end
          end
          state_q <= StLine;
        end

        // The next line of the sprite's data
        StLine: begin
          if (render_q) begin
            height_q       <= vsum[15:8];
            r_q[RVSizAcum] <= {8'd0, vsum[7:0]};
          end
          rows_q       <= '0;
          r_q[RTmpAdr] <= r_q[RSprdLine];
          bits_q       <= '0;
          have_q       <= '0;
          fill_q       <= 2'd3;
          state_q      <= StLineRead;
        end
        StLineRead: begin
          if (mem_ready_i) begin
            r_q[RTmpAdr] <= r_q[RTmpAdr] + 16'd1;
            fill_q       <= fill_q - 2'd1;
            if (fill_q == 2'd3) off_q <= mem_rdata_i;
            if (fill_q == 2'd1) state_q <= StLineGot;
          end
        end
        StLineGot: begin
          r_q[RSprdOff] <= {8'd0, off_q};
          if (off_q == '0) last_quad_q <= 1'b1;
          if (!render_q) begin
            r_q[RSprdLine] <= r_q[RSprdLine] + 16'(off_q);
            state_q        <= (off_q <= 8'd1) ? StQuadEnd : StLine;
          end else begin
            if (off_q == 8'd1) r_q[RSprdLine] <= r_q[RSprdLine] + 16'd1;
            state_q <= (off_q <= 8'd1) ? StQuadEnd : StRow;
          end
        end

        // The next line of the screen, with the same data
        StRow: begin
          if (rows_q == height_q || row_out) begin
            state_q <= StLineEnd;
          end else begin
            rows_q <= rows_q + 8'd1;
            if (in_y) begin
              r_q[RHPos]     <= r_q[RHPos] + {{8{r_q[RTiltAcum][15]}}, r_q[RTiltAcum][15:8]};
              r_q[RTiltAcum] <= {8'd0, r_q[RTiltAcum][7:0]};
              r_q[RTmpAdr]   <= r_q[RSprdLine];
              bits_q         <= '0;
              have_q         <= '0;
              fill_q         <= 2'd3;
              state_q        <= StRowRead;
            end else begin
              // Not visible yet: the same as StRowEnd, in one clock
              voff_q <= moved(voff_q, vneg);
              if (depth[1]) r_q[RHSiz] <= r_q[RHSiz] + r_q[RStretch];
              if (depth == 2'd3) r_q[RTiltAcum] <= r_q[RTiltAcum] + r_q[RTilt];
            end
          end
        end
        StRowRead: begin
          if (mem_ready_i) begin
            r_q[RTmpAdr] <= r_q[RTmpAdr] + 16'd1;
            fill_q       <= fill_q - 2'd1;
            if (fill_q == 2'd3) begin
              off_q <= mem_rdata_i;
            end else begin
              bits_q <= bits_in;
              have_q <= have_q + 5'd8;
            end
            if (fill_q == 2'd1) state_q <= StRowGot;
          end
        end
        StRowGot: begin
          bits_left_q <= line_bits;
          repeat_q    <= lit ? literals : 11'd0;
          pack_lit_q  <= lit;
          hacc_q      <= r_q[RHSizOff];
          on_screen_q <= 1'b0;
          hoff_q      <= hpos - hstart;
          if (quad_q == '0) begin
            hfirst_q    <= hneg;
            hfirst_ok_q <= 1'b1;
          end else if (!hfirst_ok_q || hfirst_q != hneg) begin
            hoff_q <= moved(hpos - hstart, hneg);
          end
          state_q <= StPacket;
        end

        // The next pixel, or the next packet of pixels. repeat_q is how many are left.
        StPacket: begin
          if (repeat_q != '0) begin
            if (pack_lit_q) begin
              state_q <= StLiteral;
            end else begin
              repeat_q <= repeat_q - 11'd1;
              state_q  <= StPixel;
              hacc_q   <= {8'd0, hsum[7:0]};
              cols_q   <= hsum[15:8];
            end
          end else if (lit) begin
            state_q <= StRowEnd;
          end else if (taking) begin
            pack_lit_q <= taken[0];
            state_q    <= StCount;
          end
        end
        StCount: begin
          if (taking) begin
            repeat_q <= pack_lit_q ? (11'(taken) + 11'd1) : 11'(taken);
            if (pack_lit_q) state_q <= StLiteral;
            else state_q <= (taken == '0) ? StRowEnd : StPen;
          end
        end
        StPen, StLiteral: begin
          if (taking) begin
            pixel_q <= pens_q[taken];
            hacc_q  <= {8'd0, hsum[7:0]};
            cols_q  <= hsum[15:8];
            state_q <= StPixel;
            if (state_q == StLiteral) begin
              repeat_q <= repeat_q - 11'd1;
              // A last pixel of 0 is dropped.
              if (lit && repeat_q == 11'd1 && taken == '0) state_q <= StRowEnd;
            end
          end
        end

        // One column of the screen. This is also the read of the picture, if the pixel is painted.
        StPixel: begin
          if (cols_q == '0) begin
            state_q <= after_pixel;
          end else if (in_x) begin
            on_screen_q <= 1'b1;
            ever_on_q   <= 1'b1;
            if (paint_vid) begin
              if (mem_ready_i) begin
                byte_kept_q <= mem_rdata_i;
                if (kind == 3'd6) ticks_q <= ticks_q + 24'd6;  // one read to look, one to change
                state_q     <= StVidWrite;
              end
            end else if (paint_coll) begin
              state_q <= StCollRead;
            end else begin
              cols_q <= cols_q - 8'd1;
              hoff_q <= moved(hoff_q, hneg);
              if (cols_q == 8'd1) state_q <= after_pixel;
            end
          end else if (on_screen_q || leaving) begin
            // The rest is outside as well. The position stays, as it could overflow.
            state_q <= after_pixel;
          end else if (outside > 18'(cols_q)) begin
            hoff_q  <= hoff_jump;
            state_q <= after_pixel;
          end else begin
            hoff_q <= hneg ? (Width - 18'sd1) : 18'sd0;
            cols_q <= cols_q - outside[7:0];
          end
        end
        StVidWrite: begin
          if (mem_ready_i) begin
            if (paint_coll) begin
              state_q <= StCollRead;
            end else begin
              cols_q  <= cols_q - 8'd1;
              hoff_q  <= moved(hoff_q, hneg);
              state_q <= (cols_q == 8'd1) ? after_pixel : StPixel;
            end
          end
        end
        StCollRead: begin
          if (mem_ready_i) begin
            byte_kept_q <= mem_rdata_i;
            if (kind != 3'd0) begin
              ticks_q <= ticks_q + 24'd6;
              if ((hoff_q[0] ? mem_rdata_i[3:0] : mem_rdata_i[7:4]) > collision_q) begin
                collision_q <= hoff_q[0] ? mem_rdata_i[3:0] : mem_rdata_i[7:4];
              end
            end
            state_q <= StCollWrite;
          end
        end
        StCollWrite: begin
          if (mem_ready_i) begin
            cols_q  <= cols_q - 8'd1;
            hoff_q  <= moved(hoff_q, hneg);
            state_q <= (cols_q == 8'd1) ? after_pixel : StPixel;
          end
        end

        StRowEnd: begin
          voff_q <= moved(voff_q, vneg);
          if (depth[1]) r_q[RHSiz] <= r_q[RHSiz] + r_q[RStretch];
          if (depth == 2'd3) r_q[RTiltAcum] <= r_q[RTiltAcum] + r_q[RTilt];
          state_q <= StRow;
        end
        StLineEnd: begin
          if (sprsys_q[4]) r_q[RVSiz] <= r_q[RVSiz] + grow;
          r_q[RSprdLine] <= r_q[RSprdLine] + r_q[RSprdOff];
          state_q        <= StLine;
        end

        StQuadEnd: begin
          quadrant_q <= quadrant_q + 2'd1;
          quad_q     <= quad_q + 2'd1;
          if (quad_q == 2'd3 || last_quad_q) begin
            if (collides && !(kind inside {3'd0, 3'd1, 3'd5})) state_q <= StDeposit;
            else state_q <= everon_q ? StOffRead : StNext;
          end else begin
            state_q <= StQuad;
          end
        end
        StDeposit: if (mem_ready_i) state_q <= everon_q ? StOffRead : StNext;
        StOffRead: begin
          if (mem_ready_i) begin
            byte_kept_q <= mem_rdata_i;
            state_q     <= StOffWrite;
          end
        end
        StOffWrite: if (mem_ready_i) state_q <= StNext;
        default: state_q <= StIdle;
      endcase
    end
  end

  logic unused;
  assign unused = ^{sprctl0_q[3], sprctl1_q[6], sprcoll_q[7:6], sprcoll_q[4], sprsys_q[2],
                    sprsys_q[0], row_offset[0]};

  ///////////
  // Reads //
  ///////////

  always_comb begin
    reg_rdata_o = 8'hFF;
    if (reg_addr_i < 8'h30) begin
      reg_rdata_o = reg_addr_i[0] ? r_q[reg_addr_i[5:1]][15:8] : r_q[reg_addr_i[5:1]][7:0];
    end else begin
      unique case (reg_addr_i)
        8'h52: reg_rdata_o = abcd_q[7:0];
        8'h53: reg_rdata_o = abcd_q[15:8];
        8'h54: reg_rdata_o = abcd_q[23:16];
        8'h55: reg_rdata_o = abcd_q[31:24];
        8'h56: reg_rdata_o = np_q[7:0];
        8'h57: reg_rdata_o = np_q[15:8];
        8'h60: reg_rdata_o = efgh_q[7:0];
        8'h61: reg_rdata_o = efgh_q[15:8];
        8'h62: reg_rdata_o = efgh_q[23:16];
        8'h63: reg_rdata_o = efgh_q[31:24];
        8'h6C: reg_rdata_o = jklm_q[7:0];
        8'h6D: reg_rdata_o = jklm_q[15:8];
        8'h6E: reg_rdata_o = jklm_q[23:16];
        8'h6F: reg_rdata_o = jklm_q[31:24];
        8'h88: reg_rdata_o = 8'h01;
        8'h92: reg_rdata_o = {1'b0, mathbit_q, 1'b0, sprsys_q[4:3], 1'b0, sprsys_q[1], 1'b0};
        8'hB0: begin
          reg_rdata_o = joystick_i;
          if (sprsys_q[3]) begin          // left-handed
            reg_rdata_o[7:4] = {joystick_i[6], joystick_i[7], joystick_i[4], joystick_i[5]};
          end
        end
        8'hB1: reg_rdata_o = switches_i;
        default: ;
      endcase
    end
  end

endmodule
