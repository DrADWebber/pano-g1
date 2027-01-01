// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The 6569 of the Commodore 64: its video chip for PAL, exact to the cycle.
//
// Each cycle of the machine has three steps here: the rules for that cycle, the reads from memory, and 8 pixels.
// ready_o says that the reads are done, so the CPU may have the memory. idle_o says that the pixels are done too.
// Only then may the CPU use the registers.
//
// Cycle c, from 1 to 63, draws the pixels with X from 8c - 108. Only X from 24 and lines from 31 are shown: 320 x 240.
//
// Not here: the light pen, sprites that wrap around at the end of a line, collisions outside of X from 4 to 395, and
// the wrong data that the chip reads when a bad line starts late.

module c64_vic (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        tick_i,         // start a cycle. Only while idle_o
  output logic        ready_o,
  output logic        idle_o,
  output logic        ba_o,           // 0: the CPU has to wait before it reads. Valid with ready_o
  output logic        irq_o,

  input  logic        reg_we_i,
  input  logic        reg_re_i,       // for the registers that change when they are read
  input  logic [5:0]  reg_addr_i,
  input  logic [7:0]  reg_wdata_i,
  output logic [7:0]  reg_rdata_o,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic        mem_colour_o,   // the colour RAM, and not the 16 KB that the chip sees
  output logic [13:0] mem_addr_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i,

  output logic        pix_valid_o,
  output logic [7:0]  pix_y_o,
  output logic [8:0]  pix_x_o,
  output logic [3:0]  pix_colour_o,
  input  logic        pix_ready_i,
  output logic        frame_o         // the picture is complete
);

  localparam logic [8:0] LastLine  = 9'd311;
  localparam logic [5:0] LastCycle = 6'd63;

  ///////////////
  // Registers //
  ///////////////

  logic [7:0][8:0] sx_q;
  logic [7:0][7:0] sy_q;
  logic [7:0][3:0] scolour_q;
  logic [1:0][3:0] smulti_q;
  logic [3:0][3:0] back_q;
  logic [3:0]      border_q;
  logic [6:0]      cr1_q;
  logic [5:0]      cr2_q;
  logic [8:0]      compare_q;
  logic [7:0]      enable_q, tall_q, behind_q, multi_q, wide_q;
  logic [7:1]      pointers_q;
  logic [3:0]      latch_q, mask_q;
  logic [7:0]      hit_sprite_q, hit_back_q;

  logic ecm, bmm, den, mcm;
  assign {ecm, bmm, den} = cr1_q[6:4];
  assign mcm             = cr2_q[4];
  assign irq_o           = |(latch_q & mask_q);

  //////////////
  // Sequence //
  //////////////

  typedef enum logic [3:0] {
    StIdle, StRule, StSprites, StFetch, StPtr, StData, StGraphics, StMatrix, StColour, StEdge,
    StDraw
  } state_e;

  state_e     state_q;
  logic [2:0] n_q;                    // sprite, or byte of its data
  logic [5:0] cycle_q;
  logic [8:0] line_q;

  logic       den_seen_q, den_seen, bad, bad_q, bad_range, text_q, text_now;
  logic [9:0] vc_q, vcbase_q;
  logic [2:0] rc_q;
  logic [5:0] column_q;
  logic [7:0] dma_q, show_q, flip_q;  // flip: the line that a tall sprite repeats is over

  // Not reset: nothing uses them before a sprite starts.
  logic [5:0] mc [8];
  logic [5:0] mcbase [8];

  assign den_seen  = den_seen_q | ((line_q == 9'h030) & den);
  assign bad_range = (line_q >= 9'h030) & (line_q <= 9'h0F7);
  assign bad       = bad_range & (line_q[2:0] == cr1_q[2:0]) & den_seen;
  assign text_now  = text_q | bad;

  assign idle_o  = (state_q == StIdle);
  assign ready_o = (state_q inside {StIdle, StEdge, StDraw});

  // Sprite n reads its data in cycle 58 + 2n, and stops the CPU from 3 cycles before to 1 after.
  logic [7:0] sprite_now, sprite_ba;
  for (genvar i = 0; i < 8; i++) begin : gen_when
    localparam int unsigned At = (57 + 2 * i) % 63;              // counting from 0
    logic [4:0] near;
    for (genvar k = 0; k < 5; k++) begin : gen_near
      assign near[k] = (cycle_q == 6'((At + 60 + k) % 63 + 1));
    end
    assign sprite_now[i] = near[3];
    assign sprite_ba[i]  = |near;
  end

  logic [2:0] sprite;                 // whose data comes in this cycle
  logic       sprite_reads, graphics, matrix;
  always_comb begin
    sprite = '0;
    for (int unsigned i = 0; i < 8; i++) begin
      if (sprite_now[i]) sprite = 3'(i);
    end
  end
  assign sprite_reads = |(sprite_now & dma_q);
  assign graphics     = (cycle_q >= 6'd16) & (cycle_q <= 6'd55);
  assign matrix       = bad_q & (cycle_q >= 6'd15) & (cycle_q <= 6'd54);
  assign ba_o         = ~((bad_q & (cycle_q >= 6'd12) & (cycle_q <= 6'd54)) |
                          (|(sprite_ba & dma_q)));

  logic step, per_sprite, last_pixel, raster_we;
  assign per_sprite = (cycle_q inside {6'd15, 6'd16, 6'd55, 6'd56, 6'd58});

  // What the rules do with one sprite
  logic       in_line, starts;
  logic [5:0] base_now, base_next;
  assign in_line   = (sy_q[n_q] == line_q[7:0]);
  assign starts    = (cycle_q inside {6'd55, 6'd56}) & enable_q[n_q] & in_line & ~dma_q[n_q];
  assign base_now  = mcbase[n_q];
  assign base_next = starts ? 6'd0 : base_now + ((cycle_q == 6'd15) ? 6'd2 : 6'd1);

  always_ff @(posedge clk_i) begin
    if (state_q == StSprites && (starts || (flip_q[n_q] && (cycle_q inside {6'd15, 6'd16})))) begin
      mcbase[n_q] <= base_next;
    end
  end

  logic [2:0] mc_at;
  logic       mc_we;
  assign mc_at = (state_q == StSprites) ? n_q : sprite;
  assign mc_we = ((state_q == StSprites) & (cycle_q == 6'd58)) |
                 ((state_q == StData) & mem_ready_i);
  always_ff @(posedge clk_i) begin
    if (mc_we) mc[mc_at] <= (state_q == StSprites) ? base_now : mc[mc_at] + 6'd1;
  end

  assign frame_o = tick_i & (cycle_q == LastCycle) & (line_q == LastLine);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q    <= StIdle;
      n_q        <= '0;
      cycle_q    <= LastCycle;
      line_q     <= LastLine;
      den_seen_q <= 1'b0;
      bad_q      <= 1'b0;
      text_q     <= 1'b0;
      vc_q       <= '0;
      vcbase_q   <= '0;
      rc_q       <= '0;
      column_q   <= '0;
      dma_q      <= '0;
      show_q     <= '0;
      flip_q     <= '1;
    end else begin
      unique case (state_q)
        StIdle: begin
          if (tick_i) begin
            state_q <= StRule;
            cycle_q <= cycle_q + 6'd1;
            if (cycle_q == LastCycle) begin
              cycle_q <= 6'd1;
              line_q  <= line_q + 9'd1;
              if (line_q == LastLine) begin
                line_q     <= '0;
                vcbase_q   <= '0;
                den_seen_q <= 1'b0;
              end
            end
          end
        end

        StRule: begin
          state_q    <= per_sprite ? StSprites : StFetch;
          n_q        <= '0;
          den_seen_q <= den_seen;
          bad_q      <= bad;
          text_q     <= text_now;
          if (cycle_q == 6'd14) begin
            vc_q     <= vcbase_q;
            column_q <= '0;
            if (bad) rc_q <= '0;
          end
          if (cycle_q == 6'd55) flip_q <= flip_q ^ tall_q;
          if (cycle_q == 6'd58) begin
            if (rc_q == 3'd7) begin
              text_q   <= bad;
              vcbase_q <= vc_q;
            end
            if ((rc_q == 3'd7) ? bad : text_now) rc_q <= rc_q + 3'd1;
          end
        end

        StSprites: begin
          n_q <= n_q + 3'd1;
          if (n_q == 3'd7) state_q <= StFetch;
          unique case (cycle_q)
            6'd16: if (((flip_q[n_q] ? base_next : base_now) == 6'd63)) dma_q[n_q] <= 1'b0;
            6'd55, 6'd56: begin
              if (starts) begin
                dma_q[n_q] <= 1'b1;
                if (tall_q[n_q]) flip_q[n_q] <= 1'b0;
              end
            end
            6'd58: begin
              if (!dma_q[n_q]) show_q[n_q] <= 1'b0;
              else if (in_line) show_q[n_q] <= 1'b1;
            end
            default: ;
          endcase
        end

        StFetch: begin
          if (sprite_reads) state_q <= StPtr;
          else if (graphics) state_q <= StGraphics;
          else if (matrix) state_q <= StMatrix;
          else state_q <= StEdge;
        end
        StPtr: if (mem_ready_i) state_q <= StData;
        StData: begin
          if (mem_ready_i) begin
            n_q <= n_q + 3'd1;
            if (n_q[1:0] == 2'd2) state_q <= StEdge;
          end
        end
        StGraphics: begin
          if (mem_ready_i) begin
            state_q <= matrix ? StMatrix : StEdge;
            if (text_q) begin
              vc_q     <= vc_q + 10'd1;
              column_q <= column_q + 6'd1;
            end
          end
        end
        StMatrix: if (mem_ready_i) state_q <= StColour;
        StColour: if (mem_ready_i) state_q <= StEdge;

        StEdge: begin
          n_q     <= '0;
          state_q <= (cycle_q >= 6'd14 && cycle_q <= 6'd62) ? StDraw : StIdle;
        end
        StDraw: begin
          if (step) begin
            n_q <= n_q + 3'd1;
            if (last_pixel) state_q <= StIdle;
          end
        end
        default: state_q <= StIdle;
      endcase
      if (state_q == StPtr) n_q <= '0;

      // A new scroll position can start a bad line in the middle of one.
      if (raster_we && reg_addr_i == 6'h11) begin
        if (line_q == 9'h030 && reg_wdata_i[4]) den_seen_q <= 1'b1;
        if (bad_range && line_q[2:0] == reg_wdata_i[2:0] &&
            (den_seen_q || (line_q == 9'h030 && reg_wdata_i[4]))) text_q <= 1'b1;
      end
      if (reg_we_i && reg_addr_i == 6'h17) flip_q <= flip_q | ~reg_wdata_i;
    end
  end

  ////////////
  // Memory //
  ////////////

  logic [7:0] codes [40];             // the line of text on the screen, and its colours
  logic [3:0] colours [40];
  logic [7:0] code;
  logic [3:0] colour;
  logic [7:0] ptr_q;

  assign code   = text_q ? codes[column_q] : 8'd0;
  assign colour = text_q ? colours[column_q] : 4'd0;

  always_ff @(posedge clk_i) begin
    if (state_q == StMatrix && mem_ready_i) codes[column_q] <= mem_rdata_i;
    if (state_q == StColour && mem_ready_i) colours[column_q] <= mem_rdata_i[3:0];
    if (state_q == StPtr && mem_ready_i) ptr_q <= mem_rdata_i;
  end

  assign mem_valid_o  = (state_q inside {StPtr, StData, StGraphics, StMatrix, StColour});
  assign mem_colour_o = (state_q == StColour);

  always_comb begin
    unique case (state_q)
      StPtr:    mem_addr_o = {pointers_q[7:4], 7'h7F, sprite};
      StData:   mem_addr_o = {ptr_q, mc[sprite]};
      StGraphics: begin
        if (!text_q) mem_addr_o = 14'h3FFF;
        else if (bmm) mem_addr_o = {pointers_q[3], vc_q, rc_q};
        else mem_addr_o = {pointers_q[3:1], code, rc_q};
        if (ecm) mem_addr_o[10:9] = 2'b00;
      end
      default:  mem_addr_o = {pointers_q[7:4], vc_q};
    endcase
  end

  // The next 8 pixels of the graphics, with what gives them their colours
  logic [7:0] bits_q, code_q;
  logic [3:0] colour_q;
  logic       bits_new_q;

  logic [7:0][23:0] data_q;           // of the sprites

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      bits_q     <= '0;
      code_q     <= '0;
      colour_q   <= '0;
      bits_new_q <= 1'b0;
      data_q     <= '0;
    end else begin
      if (state_q == StRule) bits_new_q <= 1'b0;
      if (state_q == StGraphics && mem_ready_i) begin
        bits_q     <= mem_rdata_i;
        code_q     <= code;
        colour_q   <= colour;
        bits_new_q <= 1'b1;
      end
      if (state_q == StData && mem_ready_i) begin
        for (int unsigned i = 0; i < 8; i++) begin
          if (sprite == 3'(i)) data_q[i] <= {data_q[i][15:0], mem_rdata_i};
        end
      end
    end
  end

  //////////////////////////
  // Pixels of the matrix //
  //////////////////////////

  // A pixel is 1 bit for the foreground, and then a colour or 16 + the number of a background colour. The colour of
  // the background is only looked up when the pixel is drawn, because programs change it in the middle of a line.
  typedef struct packed {
    logic       front;
    logic       back;
    logic [3:0] colour;
  } pixel_t;

  localparam pixel_t Empty = '{front: 1'b0, back: 1'b1, colour: 4'd0};

  pixel_t [10:0] queue_q;
  pixel_t        fresh, now;
  logic          pairs, bit_now;
  logic [1:0]    pair;

  assign bit_now = bits_q[3'd7 - n_q];
  assign pair    = {bits_q[{2'd3 - n_q[2:1], 1'b1}], bits_q[{2'd3 - n_q[2:1], 1'b0}]};
  assign pairs   = mcm & (bmm | colour_q[3]);

  always_comb begin
    fresh       = Empty;
    fresh.front = pairs ? pair[1] : bit_now;
    if (ecm && (bmm || mcm)) begin
      fresh.back = 1'b0;                                         // no such mode: black
    end else if (pairs) begin
      unique case (pair)
        2'd0: ;
        2'd1: begin
          fresh.back   = ~bmm;
          fresh.colour = bmm ? code_q[7:4] : 4'd1;
        end
        2'd2: begin
          fresh.back   = ~bmm;
          fresh.colour = bmm ? code_q[3:0] : 4'd2;
        end
        default: begin
          fresh.back   = 1'b0;
          fresh.colour = bmm ? colour_q : {1'b0, colour_q[2:0]};
        end
      endcase
    end else if (bmm) begin
      fresh.back   = 1'b0;
      fresh.colour = bit_now ? code_q[7:4] : code_q[3:0];
    end else if (bit_now) begin
      fresh.back   = 1'b0;
      fresh.colour = {colour_q[3] & ~mcm, colour_q[2:0]};
    end else if (ecm) begin
      fresh.colour = {2'b00, code_q[7:6]};
    end
  end

  // They appear 4 pixels after the start of the cycle, and up to 7 more when scrolled.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      queue_q <= {11{Empty}};
    end else if (step) begin
      queue_q <= {Empty, queue_q[10:1]};
      for (int unsigned i = 0; i < 8; i++) begin
        if (bits_new_q && cr2_q[2:0] == 3'(i)) queue_q[3 + i] <= fresh;
      end
    end
  end

  /////////////
  // Borders //
  /////////////

  logic [8:0] x_q;
  logic       side_q, side_now, above_q, above_now, above_new, at_left, at_right;
  logic [8:0] top, bottom;

  assign top       = cr1_q[3] ? 9'd51 : 9'd55;
  assign bottom    = cr1_q[3] ? 9'd251 : 9'd247;
  assign above_new = (line_q == bottom) | (above_q & ~((line_q == top) & den));
  assign at_left   = (x_q == (cr2_q[3] ? 9'd24 : 9'd31));
  assign at_right  = (x_q == (cr2_q[3] ? 9'd344 : 9'd335));
  assign above_now = at_left ? above_new : above_q;
  assign side_now  = at_right | (side_q & ~(at_left & ~above_now));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      x_q     <= '0;
      side_q  <= 1'b1;
      above_q <= 1'b1;
    end else begin
      if (state_q == StEdge) begin
        x_q <= {cycle_q, 3'd0} - 9'd108;
        if (cycle_q == LastCycle) above_q <= above_new;
      end
      if (step) begin
        x_q     <= x_q + 9'd1;
        side_q  <= side_now;
        above_q <= above_now;
      end
    end
  end

  /////////////
  // Sprites //
  /////////////

  logic [7:0]      dot, dot_back;     // the sprite has a pixel here; it is behind the foreground
  logic [7:0][3:0] dot_colour;

  for (genvar i = 0; i < 8; i++) begin : gen_sprite
    logic [9:0]  off;
    logic [4:0]  at;
    logic [1:0]  two;
    logic        in_x;
    assign off  = {1'b0, x_q} - {1'b0, sx_q[i]};
    assign at   = wide_q[i] ? off[5:1] : off[4:0];
    // Up to 23, or 47 for a wide one
    assign in_x = ~off[9] & (off[8:6] == '0) & (wide_q[i] | ~off[5]) & (at[4:3] != 2'b11);

    always_comb begin
      two = '0;
      for (int unsigned k = 0; k < 12; k++) begin
        if (at[4:1] == 4'(k)) two = data_q[i][2*(11-k)+:2];
      end
    end

    assign dot[i]      = show_q[i] & in_x & (multi_q[i] ? (two != '0) : (at[0] ? two[0] : two[1]));
    assign dot_back[i] = behind_q[i];
    always_comb begin
      dot_colour[i] = scolour_q[i];
      if (multi_q[i] && two == 2'd1) dot_colour[i] = smulti_q[0];
      if (multi_q[i] && two == 2'd3) dot_colour[i] = smulti_q[1];
    end
  end

  logic       two_hit;
  logic [3:0] chosen;
  assign two_hit = |(dot & (dot - 8'd1));

  always_comb begin
    now    = above_now ? Empty : queue_q[0];
    chosen = now.back ? back_q[now.colour[1:0]] : now.colour;
    // The sprite with the lowest number wins, even if it is then hidden.
    for (int i = 7; i >= 0; i--) begin
      if (dot[i]) begin
        chosen = dot_colour[i];
        if (dot_back[i] && now.front) chosen = now.back ? back_q[now.colour[1:0]] : now.colour;
      end
    end
    if (side_now) chosen = border_q;
  end

  logic shown;
  assign shown        = (x_q >= 9'd24) & (x_q < 9'd344) & (line_q >= 9'd31) & (line_q < 9'd271);
  assign pix_valid_o  = (state_q == StDraw) & shown;
  assign pix_y_o      = 8'(line_q - 9'd31);
  assign pix_x_o      = x_q - 9'd24;
  assign pix_colour_o = chosen;
  assign step         = (state_q == StDraw) & (pix_ready_i | ~shown);
  assign last_pixel   = (n_q == 3'd7);

  ////////////////////////////////
  // Register access, interrupt //
  ////////////////////////////////

  logic [8:0] compare_new;
  logic       raster_hit, raster_new;

  assign raster_we   = reg_we_i & (reg_addr_i inside {6'h11, 6'h12});
  assign compare_new = reg_addr_i[0] ? {reg_wdata_i[7], compare_q[7:0]} :
                                       {compare_q[8], reg_wdata_i};
  // Line 0 is compared a cycle late.
  assign raster_hit  = (state_q == StRule) & (line_q == compare_q) &
                       (cycle_q == ((line_q == '0) ? 6'd2 : 6'd1));
  assign raster_new  = raster_we & (compare_new != compare_q) & (compare_new == line_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      sx_q         <= '0;
      sy_q         <= '0;
      scolour_q    <= '0;
      smulti_q     <= '0;
      back_q       <= '0;
      border_q     <= '0;
      cr1_q        <= '0;
      cr2_q        <= '0;
      compare_q    <= '0;
      enable_q     <= '0;
      tall_q       <= '0;
      behind_q     <= '0;
      multi_q      <= '0;
      wide_q       <= '0;
      pointers_q   <= '0;
      latch_q      <= '0;
      mask_q       <= '0;
      hit_sprite_q <= '0;
      hit_back_q   <= '0;
    end else begin
      if (raster_hit || raster_new) latch_q[0] <= 1'b1;
      if (step) begin
        if (two_hit) begin
          hit_sprite_q <= hit_sprite_q | dot;
          if (hit_sprite_q == '0) latch_q[2] <= 1'b1;
        end
        if (now.front && dot != '0) begin
          hit_back_q <= hit_back_q | dot;
          if (hit_back_q == '0) latch_q[1] <= 1'b1;
        end
      end
      if (reg_re_i && reg_addr_i == 6'h1E) hit_sprite_q <= '0;
      if (reg_re_i && reg_addr_i == 6'h1F) hit_back_q <= '0;
      if (raster_we) compare_q <= compare_new;
      if (reg_we_i) begin
        for (int unsigned i = 0; i < 8; i++) begin
          if (reg_addr_i == 6'(2 * i)) sx_q[i][7:0] <= reg_wdata_i;
          if (reg_addr_i == 6'(2 * i + 1)) sy_q[i] <= reg_wdata_i;
          if (reg_addr_i == 6'(39 + i)) scolour_q[i] <= reg_wdata_i[3:0];
        end
        unique case (reg_addr_i)
          6'h10: for (int unsigned i = 0; i < 8; i++) sx_q[i][8] <= reg_wdata_i[i];
          6'h11: cr1_q <= reg_wdata_i[6:0];
          6'h15: enable_q <= reg_wdata_i;
          6'h16: cr2_q <= reg_wdata_i[5:0];
          6'h17: tall_q <= reg_wdata_i;
          6'h18: pointers_q <= reg_wdata_i[7:1];
          6'h19: latch_q <= latch_q & ~reg_wdata_i[3:0];
          6'h1A: mask_q <= reg_wdata_i[3:0];
          6'h1B: behind_q <= reg_wdata_i;
          6'h1C: multi_q <= reg_wdata_i;
          6'h1D: wide_q <= reg_wdata_i;
          6'h20: border_q <= reg_wdata_i[3:0];
          6'h21, 6'h22, 6'h23, 6'h24: back_q[2'(reg_addr_i[2:0] - 3'd1)] <= reg_wdata_i[3:0];
          6'h25: smulti_q[0] <= reg_wdata_i[3:0];
          6'h26: smulti_q[1] <= reg_wdata_i[3:0];
          default: ;
        endcase
      end
    end
  end

  always_comb begin
    reg_rdata_o = 8'hFF;
    if (reg_addr_i[5:4] == 2'b00) begin
      reg_rdata_o = reg_addr_i[0] ? sy_q[reg_addr_i[3:1]] : sx_q[reg_addr_i[3:1]][7:0];
    end
    unique case (reg_addr_i)
      6'h10: for (int unsigned i = 0; i < 8; i++) reg_rdata_o[i] = sx_q[i][8];
      6'h11: reg_rdata_o = {line_q[8], cr1_q};
      6'h12: reg_rdata_o = line_q[7:0];
      6'h13, 6'h14: reg_rdata_o = 8'h00;
      6'h15: reg_rdata_o = enable_q;
      6'h16: reg_rdata_o = {2'b11, cr2_q};
      6'h17: reg_rdata_o = tall_q;
      6'h18: reg_rdata_o = {pointers_q, 1'b1};
      6'h19: reg_rdata_o = {irq_o, 3'b111, latch_q};
      6'h1A: reg_rdata_o = {4'hF, mask_q};
      6'h1B: reg_rdata_o = behind_q;
      6'h1C: reg_rdata_o = multi_q;
      6'h1D: reg_rdata_o = wide_q;
      6'h1E: reg_rdata_o = hit_sprite_q;
      6'h1F: reg_rdata_o = hit_back_q;
      6'h20: reg_rdata_o = {4'hF, border_q};
      6'h21, 6'h22, 6'h23, 6'h24: reg_rdata_o = {4'hF, back_q[2'(reg_addr_i[2:0] - 3'd1)]};
      6'h25: reg_rdata_o = {4'hF, smulti_q[0]};
      6'h26: reg_rdata_o = {4'hF, smulti_q[1]};
      6'h27, 6'h28, 6'h29, 6'h2A, 6'h2B, 6'h2C, 6'h2D, 6'h2E:
        reg_rdata_o = {4'hF, scolour_q[3'(reg_addr_i[2:0] + 3'd1)]};
      default: ;
    endcase
  end

endmodule
