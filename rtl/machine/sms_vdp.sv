// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The picture unit of the Master System and the Game Gear, with the modes of the TMS9918A that it comes from. The
// SG-1000 has only those.
//
// It makes a whole line when the line begins, with the registers and the memory as they are then, as fruitjam-emu does.
// Until idle_o is 1 again, the CPU has to wait.
//
// The picture is 320x240 with borders. The Game Gear shows 160x144 pixels of it, enlarged to 240x216: every other line
// is drawn twice.

module sms_vdp (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [1:0]  model_i,         // 0 Master System, 1 with 50 Hz, 2 Game Gear, 3 SG-1000

  input  logic        line_start_i,    // only when idle
  input  logic [8:0]  line_i,          // must not change until the line is done
  output logic        idle_o,
  output logic        irq_o,
  output logic [7:0]  vcount_o,

  // The CPU's ports. Hold until ready. port_rdata_o is valid in that clock.
  input  logic        port_valid_i,    // only when idle
  input  logic        port_we_i,
  input  logic        port_ctrl_i,     // control and status, and not data
  input  logic [7:0]  port_wdata_i,
  output logic        port_ready_o,
  output logic [7:0]  port_rdata_o,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic        mem_we_o,
  output logic [13:0] mem_addr_o,
  output logic [7:0]  mem_wdata_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i,

  output logic        pix_valid_o,
  output logic [7:0]  pix_y_o,
  output logic [8:0]  pix_x_o,         // 0 to 319
  output logic [11:0] pix_rgb_o,
  input  logic        pix_ready_i
);

  typedef enum logic [4:0] {
    StClear, StIdle, StPortRead, StPortWrite, StSetup, StScan,
    // One sprite
    StSlot, StSpriteX, StSpriteTile, StSpriteColour, StSpriteData, StMerge, StMergeNext,
    // The tiles behind them
    StTiles, StName, StNameHigh, StData, StColour, StTileWait, StDrain, StEvent
  } state_e;

  state_e state_q;

  ///////////////
  // Registers //
  ///////////////

  logic [10:0][7:0] r_q;
  logic [13:0]      addr_q;
  logic [1:0]       code_q;
  logic             latch_q, line_irq_q;
  logic [7:0]       buffer_q, status_q, line_count_q, vscroll_q, gg_latch_q;
  logic [4:0]       clear_q;

  logic is_pal, is_gg, is_tms;
  assign is_pal = (model_i == 2'd1);
  assign is_gg  = (model_i == 2'd2);
  assign is_tms = (model_i == 2'd3);

  logic       mode4, text, multi, bitmap, blank;
  logic       h224, h240, h192;
  logic [7:0] height;
  assign mode4  = r_q[0][2] & ~is_tms;
  assign text   = ~mode4 & r_q[1][4];
  assign bitmap = r_q[0][1];
  assign multi  = ~bitmap & r_q[1][3];
  assign blank  = ~r_q[1][6];
  assign h224   = mode4 & ~is_gg & r_q[0][1] & r_q[1][4];
  assign h240   = mode4 & is_pal & r_q[0][1] & r_q[1][3] & ~r_q[1][4];
  assign h192   = ~h224 & ~h240;
  assign height = h224 ? 8'd224 : h240 ? 8'd240 : 8'd192;

  assign irq_o  = (status_q[7] & r_q[1][5]) | (line_irq_q & r_q[0][4] & ~is_tms);
  assign idle_o = (state_q == StIdle);

  always_comb begin
    vcount_o = line_i[7:0];
    if (is_pal) begin
      if (line_i > (h224 ? 9'h102 : h240 ? 9'h10A : 9'h0F2)) vcount_o = 8'(line_i - 9'd57);
    end else if (line_i > (h224 ? 9'h0EA : 9'h0DA)) begin
      vcount_o = 8'(line_i - 9'd6);
    end
  end

  // The memory of colours, with 4 bits each of blue, green and red
  logic [11:0] colours [32];
  logic [11:0] colour_new;
  logic [4:0]  colour_idx;
  logic        colour_we, port_done, port_colour;
  logic [4:0]  shown_q;                // the colour of the next pixel

  assign port_colour = port_we_i & ~port_ctrl_i & (code_q == 2'd3) & ~is_tms;
  assign colour_we   = (state_q == StClear) |
                       ((state_q == StIdle) & port_valid_i & port_colour & (~is_gg | addr_q[0]));

  always_comb begin
    colour_idx = shown_q;
    if (state_q == StClear) colour_idx = clear_q;
    else if (state_q == StIdle) colour_idx = is_gg ? addr_q[5:1] : addr_q[4:0];
    colour_new = {{2{port_wdata_i[5:4]}}, {2{port_wdata_i[3:2]}}, {2{port_wdata_i[1:0]}}};
    if (is_gg) colour_new = {port_wdata_i[3:0], gg_latch_q};
    if (state_q == StClear) colour_new = '0;
  end
  always_ff @(posedge clk_i) begin
    if (colour_we) colours[colour_idx] <= colour_new;
  end

  function automatic logic [11:0] tms_colour(logic [3:0] i);
    unique case (i)
      4'd2:    return 12'h2C4;
      4'd3:    return 12'h6D7;
      4'd4:    return 12'h55E;
      4'd5:    return 12'h77F;
      4'd6:    return 12'hC55;
      4'd7:    return 12'h4EE;
      4'd8:    return 12'hF55;
      4'd9:    return 12'hF77;
      4'd10:   return 12'hCB5;
      4'd11:   return 12'hEC8;
      4'd12:   return 12'h2A3;
      4'd13:   return 12'hC5B;
      4'd14:   return 12'hCCC;
      4'd15:   return 12'hFFF;
      default: return 12'h000;
    endcase
  endfunction

  // An access to a port ends at once, unless it needs the memory.
  logic second, needs_memory;
  assign second       = port_we_i & port_ctrl_i & latch_q;
  assign needs_memory = port_ctrl_i ? second & (port_wdata_i[7:6] == 2'd0) : ~port_colour;
  assign port_done    = (state_q == StIdle) & port_valid_i & ~needs_memory;
  assign port_ready_o = port_done | ((state_q inside {StPortRead, StPortWrite}) & mem_ready_i);
  assign port_rdata_o = port_ctrl_i ? status_q | (is_tms ? 8'h00 : 8'h1F) : buffer_q;

  /////////////
  // Sprites //
  /////////////

  // The Master System's sprites have a list of places, and one of columns and tiles. The TMS9918A's have 4 bytes each.
  logic [5:0]  scan_q;
  logic [5:0]  slot_number [8];
  logic [3:0]  slot_row [8];
  logic [3:0]  count_q, slot_q, count_max;
  logic [7:0]  distance;
  logic        tall, zoom, found, scan_end;
  logic [5:0]  number;
  logic [3:0]  row;

  assign tall      = r_q[1][1];
  assign zoom      = r_q[1][0];
  assign distance  = line_i[7:0] - mem_rdata_i - 8'd1;
  assign found     = (distance[7:5] == '0) & (~distance[4] | (tall & zoom)) &
                     (~distance[3] | tall | zoom);
  assign count_max = mode4 ? 4'd8 : 4'd4;
  assign scan_end  = (mem_rdata_i == 8'hD0) & h192;
  assign number    = slot_number[slot_q[2:0]];
  assign row       = slot_row[slot_q[2:0]];

  always_ff @(posedge clk_i) begin
    if (state_q == StScan && mem_ready_i && found && !count_q[3]) begin
      slot_number[count_q[2:0]] <= scan_q;
      slot_row[count_q[2:0]]    <= zoom ? distance[4:1] : distance[3:0];
    end
  end

  logic [9:0]      sprite_x_q;         // signed
  logic [7:0]      name_q;
  logic [3:0]      paint_q;            // the colour of a TMS9918A's sprite
  logic [3:0][7:0] data_q;             // four bits of eight pixels, for a sprite or a tile
  logic [1:0]      byte_q, piece_q, piece_last;
  logic            right;              // the right half of a large sprite

  assign piece_last = {~mode4 & tall & zoom, (~mode4 & tall) | zoom};
  assign right      = zoom ? piece_q[1] : piece_q[0];

  // Eight pixels of it at their place in two words of the line: covered, and four bits of colour
  logic [4:0][7:0]  planes;
  logic [4:0][15:0] moved;
  logic [6:0]       word;
  logic             merge;

  always_comb begin
    for (int unsigned i = 0; i < 4; i++) begin
      planes[i] = mode4 ? data_q[i] : data_q[0] & {8{paint_q[i]}};
    end
    planes[4] = data_q[0];
    if (mode4) planes[4] = data_q[0] | data_q[1] | data_q[2] | data_q[3];
    for (int unsigned i = 0; i < 5; i++) begin
      logic [3:0] half;
      half = piece_q[0] ? planes[i][3:0] : planes[i][7:4];
      if (zoom) planes[i] = {{2{half[3]}}, {2{half[2]}}, {2{half[1]}}, {2{half[0]}}};
      moved[i] = {planes[i], 8'd0} >> sprite_x_q[2:0];
    end
  end
  assign merge = (state_q inside {StMerge, StMergeNext});
  assign word  = sprite_x_q[9:3] + 7'(piece_q) + 7'(state_q == StMergeNext);

  typedef logic [7:0][4:0] cells_t;
  cells_t      cells [32];
  cells_t      cell_word, cell_new;
  logic [31:0] cell_valid_q;           // the others are empty
  logic [4:0]  cell_idx;
  logic        cell_we, collision;

  // Pixels on their way out
  logic signed [9:0] x_q;

  assign cell_idx = merge ? word[4:0] : x_q[7:3];
  assign cell_we  = merge & (word[6:5] == '0);

  always_comb begin
    cell_word = cells[cell_idx];
    if (!cell_valid_q[cell_idx]) cell_word = '0;
    cell_new  = cell_word;
    collision = 1'b0;
    for (int unsigned i = 0; i < 8; i++) begin
      logic [4:0] over;
      for (int unsigned k = 0; k < 5; k++) begin
        over[k] = (state_q == StMergeNext) ? moved[k][7-i] : moved[k][15-i];
      end
      if (over[4]) begin
        cell_new[i][4] = 1'b1;
        if (cell_word[i][3:0] == '0) cell_new[i][3:0] = over[3:0];
      end
      if (over[4] && cell_word[i][4]) collision = 1'b1;
    end
  end
  always_ff @(posedge clk_i) begin
    if (cell_we) cells[cell_idx] <= cell_new;
  end

  ///////////
  // Tiles //
  ///////////

  logic [5:0]  column_q, column_last;
  logic [2:0]  fine;
  logic [4:0]  coarse;
  logic [8:0]  tile_y;
  logic [4:0]  tile_x;
  logic [4:0]  tag_q;                  // a name's high byte: priority, colours, two flips, number
  logic [2:0]  tile_row;
  logic [4:0]  fetch_row;              // in rows of eight lines
  logic [13:0] name_addr, data_addr, colour_addr;
  logic [12:0] bitmap_at;
  logic        scroll_x, scroll_y;

  assign scroll_x    = ~(r_q[0][6] & (line_i[8:4] == '0));
  assign scroll_y    = ~(r_q[0][7] & (column_q >= 6'd25));
  assign fine        = scroll_x ? r_q[8][2:0] : 3'd0;
  assign coarse      = scroll_x ? r_q[8][7:3] : 5'd0;
  assign tile_x      = column_q[4:0] - 5'd1 - coarse;
  assign column_last = mode4 ? 6'd32 : text ? 6'd39 : 6'd31;
  assign fetch_row   = line_i[7:3];

  always_comb begin
    tile_y = line_i + (scroll_y ? {1'b0, vscroll_q} : 9'd0);
    if (!h192) tile_y[8] = 1'b0;
    else if (tile_y >= 9'd224) tile_y = tile_y - 9'd224;

    if (mode4) begin
      name_addr = {r_q[2][3:1], tile_y[7:3], tile_x, 1'b0};
      if (!h192) name_addr = {r_q[2][3:2], 12'h700} + {3'd0, tile_y[7:3], tile_x, 1'b0};
      if (state_q == StNameHigh) name_addr[0] = 1'b1;
    end else if (text) begin
      // 40 to a row
      name_addr = {r_q[2][3:0], 10'(column_q) + {2'd0, fetch_row, 3'd0} + {fetch_row, 5'd0}};
    end else begin
      name_addr = {r_q[2][3:0], fetch_row, column_q[4:0]};
    end
  end

  assign tile_row    = tile_y[2:0] ^ {3{tag_q[2]}};
  assign bitmap_at   = {line_i[7:6], name_q, line_i[2:0]};
  assign colour_addr = bitmap ? {r_q[3][7], bitmap_at & {r_q[3][6:0], 6'h3F}} :
                                {r_q[3], 1'b0, name_q[7:3]};

  always_comb begin
    data_addr = {r_q[4][2:0], name_q, line_i[2:0]};
    if (state_q == StSpriteData) begin
      if (mode4) begin
        data_addr = {r_q[6][2], name_q[7:1], tall ? row[3] : name_q[0], row[2:0], byte_q};
      end else begin
        data_addr = {r_q[6][2:0], name_q[7:2], tall ? {right, row[3]} : name_q[1:0], row[2:0]};
      end
    end else if (mode4) begin
      data_addr = {tag_q[0], name_q, tile_row, byte_q};
    end else if (!text && bitmap) begin
      data_addr = {r_q[4][2], bitmap_at & {r_q[4][1:0], 11'h7FF}};
    end else if (!text && multi) begin
      data_addr[2:0] = line_i[4:2];
    end
  end

  ////////////
  // Memory //
  ////////////

  assign mem_we_o    = (state_q == StPortWrite);
  assign mem_wdata_o = port_wdata_i;

  always_comb begin
    mem_valid_o = 1'b1;
    unique case (state_q)
      StPortRead, StPortWrite: mem_addr_o = addr_q;
      StScan:         mem_addr_o = mode4 ? {r_q[5][6:1], 2'd0, scan_q} :
                                           {r_q[5][6:0], scan_q[4:0], 2'd0};
      StSpriteX:      mem_addr_o = mode4 ? {r_q[5][6:1], 1'b1, number, 1'b0} :
                                           {r_q[5][6:0], number[4:0], 2'd1};
      StSpriteTile:   mem_addr_o = mode4 ? {r_q[5][6:1], 1'b1, number, 1'b1} :
                                           {r_q[5][6:0], number[4:0], 2'd2};
      StSpriteColour: mem_addr_o = {r_q[5][6:0], number[4:0], 2'd3};
      StSpriteData, StData:    mem_addr_o = data_addr;
      StName, StNameHigh:      mem_addr_o = name_addr;
      StColour:       mem_addr_o = colour_addr;
      default: begin
        mem_valid_o = 1'b0;
        mem_addr_o  = addr_q;
      end
    endcase
  end

  ////////////
  // Pixels //
  ////////////

  // tile_q has the pixels of a tile that are left, and data_q the next tile.
  logic [3:0][7:0] tile_q;
  logic [3:0]      left_q;
  logic [2:0]      drop_q;             // pixels to the left of the screen
  logic            colours_q, over_q;  // of the tile: which 16 colours, and in front of sprites
  logic            draw_q, plain_q, ready_q, twice_q;
  logic            load, step, can_step, in_line, visible, room;
  logic [4:0]      shown;
  logic [3:0]      on_top;
  logic [3:0]      tile_pixel;
  logic [7:0]      screen_y_q;
  logic signed [8:0] screen_y;
  logic            shown_valid_q;
  logic [8:0]      shown_x_q;

  // Where the line is in the picture. Lines at the end of the last picture are the top of this one.
  logic [8:0] picture_line, lines;
  logic [4:0] top;
  logic       on_picture;
  assign lines = is_pal ? 9'd313 : 9'd262;
  assign top   = h224 ? 5'd8 : h240 ? 5'd0 : 5'd24;

  always_comb begin
    picture_line = line_i;
    if (line_i >= (is_pal ? 9'd240 : 9'd232)) picture_line = line_i - lines;
    screen_y   = picture_line + {4'd0, top};
    on_picture = (screen_y >= 0) & (screen_y < 9'sd240);
    if (is_gg) begin
      // 24 to 167
      picture_line = line_i - 9'd24;
      on_picture   = (picture_line < 9'd144);
      screen_y     = 9'd12 + {picture_line[7:0], 1'b0} - {1'b0, picture_line[8:1]};
    end
  end

  // Two pixels for each even one of the Game Gear
  logic [7:0] gg_x;
  logic       again_q, gg_again;
  assign gg_x     = shown_x_q[7:0] - 8'd48;
  assign gg_again = is_gg & ~gg_x[0] & ~again_q;

  assign room     = ~pix_valid_o | pix_ready_i;
  assign can_step = draw_q & (~shown_valid_q | (room & ~gg_again));
  assign in_line   = ~plain_q & (x_q[9:8] == '0) &
                    ~(text & ((x_q[7:3] == '0) | (x_q[7:3] == 5'd31)));
  assign visible  = ~is_gg | ((x_q >= 10'sd48) & (x_q < 10'sd208));
  assign step     = can_step & (~in_line | (ready_q & (left_q != '0) & (drop_q == '0)));
  assign load     = (state_q == StTileWait) & (left_q == '0);
  assign on_top   = cell_word[x_q[2:0]][3:0];

  always_comb begin
    for (int unsigned i = 0; i < 4; i++) tile_pixel[i] = tile_q[i][7];
    shown = {1'b1, r_q[7][3:0]};
    if (in_line && !(mode4 && r_q[0][5] && x_q[7:3] == '0)) begin
      if (on_top != '0 && !(mode4 && over_q && tile_pixel != '0)) begin
        shown = {1'b1, on_top};
      end else if (mode4 || tile_pixel != '0) begin
        shown = {colours_q, tile_pixel};
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shown_valid_q <= 1'b0;
      shown_x_q     <= '0;
      shown_q       <= '0;
      again_q       <= 1'b0;
      pix_valid_o   <= 1'b0;
      pix_y_o       <= '0;
      pix_x_o       <= '0;
      pix_rgb_o     <= '0;
    end else begin
      if (step) begin
        shown_q   <= shown;
        shown_x_q <= 9'(x_q + (is_gg ? 10'sd0 : 10'sd32));
      end
      if (step) shown_valid_q <= visible;
      else if (room && !gg_again) shown_valid_q <= 1'b0;

      if (room) begin
        pix_valid_o <= shown_valid_q;
        pix_y_o     <= screen_y_q;
        pix_x_o     <= shown_x_q;
        // 40, 41 and 42 for the first two
        if (is_gg) begin
          pix_x_o <= 9'd40 + {2'd0, gg_x[7:1]} + {1'b0, gg_x[7:1], 1'b0} +
                     {7'd0, gg_x[0], again_q};
        end
        pix_rgb_o   <= mode4 ? {colours[shown_q][3:0], colours[shown_q][7:4],
                                colours[shown_q][11:8]} : tms_colour(shown_q[3:0]);
        again_q     <= shown_valid_q & gg_again;
      end
    end
  end

  //////////////
  // Sequence //
  //////////////

  logic drained, first_line;
  assign drained    = ~draw_q & ~shown_valid_q & ~pix_valid_o;
  assign first_line = (line_i == '0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= StClear;
      clear_q      <= '0;
      r_q          <= '0;
      addr_q       <= '0;
      code_q       <= '0;
      latch_q      <= 1'b0;
      buffer_q     <= '0;
      status_q     <= '0;
      line_irq_q   <= 1'b0;
      line_count_q <= '0;
      vscroll_q    <= '0;
      gg_latch_q   <= '0;
      scan_q       <= '0;
      count_q      <= '0;
      slot_q       <= '0;
      sprite_x_q   <= '0;
      name_q       <= '0;
      paint_q      <= '0;
      data_q       <= '0;
      byte_q       <= '0;
      piece_q      <= '0;
      cell_valid_q <= '0;
      column_q     <= '0;
      tag_q        <= '0;
      tile_q       <= '0;
      left_q       <= '0;
      drop_q       <= '0;
      colours_q    <= 1'b0;
      over_q       <= 1'b0;
      draw_q       <= 1'b0;
      plain_q      <= 1'b0;
      ready_q      <= 1'b0;
      twice_q      <= 1'b0;
      x_q          <= '0;
      screen_y_q   <= '0;
    end else begin
      if (step) begin
        x_q <= x_q + 10'sd1;
        if (x_q == (is_gg ? 10'sd255 : 10'sd287)) draw_q <= 1'b0;
      end
      if ((step && in_line) || (left_q != '0 && drop_q != '0)) begin
        left_q <= left_q - 4'd1;
        for (int unsigned i = 0; i < 4; i++) tile_q[i] <= {tile_q[i][6:0], 1'b0};
      end
      if (left_q != '0 && drop_q != '0) drop_q <= drop_q - 3'd1;

      unique case (state_q)
        StClear: begin
          clear_q <= clear_q + 5'd1;
          // As the BIOS leaves them
          if (!is_tms) r_q <= {8'hFF, 8'h00, 8'h00, 8'h00, 8'hFB, {4{8'hFF}}, 8'h80, 8'h36};
          if (clear_q == '1) state_q <= StIdle;
        end

        StIdle: begin
          if (line_start_i) begin
            state_q <= StSetup;
            if (first_line) vscroll_q <= r_q[9];
          end else if (port_valid_i) begin
            if (!port_ctrl_i) begin
              latch_q <= 1'b0;
              if (port_colour) begin
                addr_q     <= addr_q + 14'd1;
                buffer_q   <= port_wdata_i;
                if (!addr_q[0]) gg_latch_q <= port_wdata_i;
              end else begin
                state_q <= port_we_i ? StPortWrite : StPortRead;
              end
            end else if (!port_we_i) begin
              status_q[7:5] <= '0;
              line_irq_q    <= 1'b0;
              latch_q       <= 1'b0;
            end else if (!latch_q) begin
              latch_q     <= 1'b1;
              addr_q[7:0] <= port_wdata_i;
            end else begin
              latch_q      <= 1'b0;
              addr_q[13:8] <= port_wdata_i[5:0];
              code_q       <= port_wdata_i[7:6];
              if (port_wdata_i[7:6] == 2'd0) state_q <= StPortRead;
              for (int unsigned i = 0; i < 11; i++) begin
                if (port_wdata_i[7] && (is_tms ? {1'b0, port_wdata_i[2:0]} == 4'(i) :
                    !port_wdata_i[6] && port_wdata_i[3:0] == 4'(i))) begin
                  r_q[i] <= addr_q[7:0];
                end
              end
            end
          end
        end
        StPortRead: begin
          if (mem_ready_i) begin
            buffer_q <= mem_rdata_i;
            addr_q   <= addr_q + 14'd1;
            state_q  <= StIdle;
          end
        end
        StPortWrite: begin
          if (mem_ready_i) begin
            buffer_q <= port_wdata_i;
            addr_q   <= addr_q + 14'd1;
            state_q  <= StIdle;
          end
        end

        StSetup: begin
          x_q          <= is_gg ? 10'sd0 : -10'sd32;
          screen_y_q   <= screen_y[7:0];
          draw_q       <= on_picture;
          plain_q      <= blank | (line_i >= {1'b0, height});
          twice_q      <= is_gg & ~line_i[0];
          ready_q      <= 1'b0;
          left_q       <= '0;
          drop_q       <= '0;
          cell_valid_q <= '0;
          scan_q       <= '0;
          count_q      <= '0;
          slot_q       <= '0;
          if (line_i >= {1'b0, height} || blank) state_q <= StDrain;
          else if (text) state_q <= StTiles;
          else state_q <= StScan;
        end

        // Which sprites are on this line?
        StScan: begin
          if (mem_ready_i) begin
            scan_q <= scan_q + 6'd1;
            if (found) count_q <= count_q + 4'd1;
            if (scan_q == (mode4 ? 6'd63 : 6'd31)) state_q <= StSlot;
            if (scan_end) begin
              state_q <= StSlot;
              count_q <= count_q;
            end else if (found && count_q == count_max) begin
              state_q     <= StSlot;
              count_q     <= count_q;
              status_q[6] <= 1'b1;
              if (!mode4 && !status_q[6]) status_q[4:0] <= scan_q[4:0];
            end
          end
        end
        StSlot: begin
          piece_q <= '0;
          byte_q  <= '0;
          state_q <= (slot_q == count_q) ? StTiles : StSpriteX;
        end
        StSpriteX: begin
          if (mem_ready_i) begin
            sprite_x_q <= {2'd0, mem_rdata_i} - ((mode4 && r_q[0][3]) ? 10'd8 : 10'd0);
            state_q    <= StSpriteTile;
          end
        end
        StSpriteTile: begin
          if (mem_ready_i) begin
            name_q  <= mem_rdata_i;
            state_q <= mode4 ? StSpriteData : StSpriteColour;
          end
        end
        StSpriteColour: begin
          if (mem_ready_i) begin
            paint_q <= mem_rdata_i[3:0];
            if (mem_rdata_i[7]) sprite_x_q <= sprite_x_q - 10'd32;
            state_q <= StSpriteData;
          end
        end
        StSpriteData: begin
          if (mem_ready_i) begin
            for (int unsigned i = 0; i < 4; i++) begin
              if (byte_q == 2'(i)) data_q[i] <= mem_rdata_i;
            end
            byte_q <= mode4 ? byte_q + 2'd1 : 2'd0;
            if (!mode4 || byte_q == '1) state_q <= StMerge;
          end
        end
        StMerge, StMergeNext: begin
          if (cell_we) begin
            cell_valid_q[cell_idx] <= 1'b1;
            if (collision) status_q[5] <= 1'b1;
          end
          if (state_q == StMerge) begin
            state_q <= StMergeNext;
          end else begin
            piece_q <= piece_q + 2'd1;
            if (piece_q == piece_last) begin
              slot_q  <= slot_q + 4'd1;
              state_q <= StSlot;
            end else begin
              state_q <= mode4 ? StMerge : StSpriteData;
            end
          end
        end

        // The tiles, one ahead of the pixels
        StTiles: begin
          ready_q  <= 1'b1;
          byte_q   <= '0;
          column_q <= {5'd0, mode4 & (fine == '0)};
          state_q  <= draw_q ? StName : StDrain;
        end
        StName: begin
          if (mem_ready_i) begin
            name_q  <= mem_rdata_i;
            state_q <= mode4 ? StNameHigh : StData;
          end
        end
        StNameHigh: begin
          if (mem_ready_i) begin
            tag_q   <= mem_rdata_i[4:0];
            state_q <= StData;
          end
        end
        StData: begin
          if (mem_ready_i) begin
            byte_q <= byte_q + 2'd1;
            if (mode4) begin
              for (int unsigned i = 0; i < 4; i++) begin
                if (byte_q == 2'(i)) begin
                  for (int unsigned k = 0; k < 8; k++) begin
                    data_q[i][k] <= tag_q[1] ? mem_rdata_i[7-k] : mem_rdata_i[k];
                  end
                end
              end
              if (byte_q == '1) state_q <= StTileWait;
            end else begin
              // Two colours: here from register 7
              byte_q  <= '0;
              state_q <= text ? StTileWait : StColour;
              for (int unsigned i = 0; i < 4; i++) begin
                data_q[i] <= (mem_rdata_i & {8{r_q[7][4+i]}}) | (~mem_rdata_i & {8{r_q[7][i]}});
              end
              if (!text) data_q[0] <= mem_rdata_i;
              if (!text && multi) begin
                state_q <= StTileWait;
                for (int unsigned i = 0; i < 4; i++) begin
                  data_q[i] <= {{4{mem_rdata_i[4+i]}}, {4{mem_rdata_i[i]}}};
                end
              end
            end
          end
        end
        StColour: begin
          if (mem_ready_i) begin
            for (int unsigned i = 0; i < 4; i++) begin
              data_q[i] <= (data_q[0] & {8{mem_rdata_i[4+i]}}) | (~data_q[0] & {8{mem_rdata_i[i]}});
            end
            state_q <= StTileWait;
          end
        end
        StTileWait: begin
          if (load) begin
            tile_q    <= data_q;
            left_q    <= text ? 4'd6 : 4'd8;
            drop_q    <= (mode4 && column_q == '0) ? 3'd0 - fine : 3'd0;
            colours_q <= mode4 & tag_q[3];
            over_q    <= tag_q[4];
            column_q  <= column_q + 6'd1;
            state_q   <= (column_q == column_last) ? StDrain : StName;
          end
        end
        StDrain: begin
          if (drained) begin
            state_q <= StEvent;
            twice_q <= 1'b0;
            if (twice_q && on_picture) begin
              // The Game Gear's line once more, below
              screen_y_q <= screen_y_q + 8'd1;
              x_q        <= '0;
              draw_q     <= 1'b1;
              left_q     <= '0;
              state_q    <= plain_q ? StDrain : StTiles;
            end
          end
        end

        // Interrupts
        StEvent: begin
          line_count_q <= r_q[10];
          if (line_i <= {1'b0, height}) begin
            if (line_count_q == '0) line_irq_q <= 1'b1;
            else line_count_q <= line_count_q - 8'd1;
          end
          if (line_i == {1'b0, height}) status_q[7] <= 1'b1;
          state_q <= StIdle;
        end
        default: state_q <= StIdle;
      endcase
    end
  end

endmodule
