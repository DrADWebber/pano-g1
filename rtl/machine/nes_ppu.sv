// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The picture unit of the NES (NTSC), a 2C02: 256x240 pixels of tiles with 64 sprites over them.
//
// tick_i lets it run for the three pixels of one CPU cycle. Eight pixels are made at once, at the time of the first one,
// and the next tile is read then. That is where games can see a difference when they change something in the middle of
// a line, and fruitjam-emu does the same.
//
// ready_o says that the three pixels are done, so the CPU may have the memory. Drawing goes on for some clocks. An
// access to the registers may only follow when idle_o is 1.

module nes_ppu (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        tick_i,
  output logic        ready_o,
  output logic        idle_o,
  output logic        nmi_o,

  // An access at the end of which the registers change. For register 7, the memory is at vram_addr_o.
  input  logic        reg_we_i,
  input  logic        reg_re_i,
  input  logic [2:0]  reg_addr_i,
  input  logic [7:0]  reg_wdata_i,
  output logic [7:0]  reg_rdata_o,
  input  logic        dma_we_i,        // reg_wdata_i goes to the sprites
  output logic [13:0] vram_addr_o,
  output logic        vram_palette_o,  // register 7 means the palette, and not the memory
  input  logic [7:0]  vram_rdata_i,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic [13:0] mem_addr_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i,

  // What it has on its address bus, for the cartridge
  input  logic        watched_i,       // the cartridge depends on it
  output logic        watch_o,
  output logic        watch_read_o,
  output logic [13:0] watch_addr_o,
  output logic [23:0] watch_time_o,

  output logic        pix_valid_o,
  output logic [7:0]  pix_y_o,
  output logic [8:0]  pix_x_o,         // 32 to 287: the middle of 320
  output logic [11:0] pix_rgb_o,
  input  logic        pix_ready_i,
  output logic        frame_o
);

  localparam logic [8:0] VblankLine = 9'd241;
  localparam logic [8:0] PreLine    = 9'd261;       // the last one, before the picture

  // The 64 colours, and again with three quarters of their brightness
  function automatic logic [11:0] colour(logic [6:0] i);
    unique case (i)
      7'h00:   return 12'h666;
      7'h01:   return 12'h028;
      7'h02:   return 12'h11A;
      7'h03:   return 12'h30A;
      7'h04:   return 12'h507;
      7'h05:   return 12'h604;
      7'h06:   return 12'h600;
      7'h07:   return 12'h520;
      7'h08:   return 12'h330;
      7'h09:   return 12'h140;
      7'h0A:   return 12'h050;
      7'h0B:   return 12'h050;
      7'h0C:   return 12'h045;
      7'h10:   return 12'hAAA;
      7'h11:   return 12'h16D;
      7'h12:   return 12'h44F;
      7'h13:   return 12'h72F;
      7'h14:   return 12'h92C;
      7'h15:   return 12'hB27;
      7'h16:   return 12'hB32;
      7'h17:   return 12'h950;
      7'h18:   return 12'h660;
      7'h19:   return 12'h380;
      7'h1A:   return 12'h190;
      7'h1B:   return 12'h083;
      7'h1C:   return 12'h078;
      7'h20:   return 12'hFFF;
      7'h21:   return 12'h6AF;
      7'h22:   return 12'h98F;
      7'h23:   return 12'hC7F;
      7'h24:   return 12'hE6F;
      7'h25:   return 12'hF6C;
      7'h26:   return 12'hF87;
      7'h27:   return 12'hE92;
      7'h28:   return 12'hBB0;
      7'h29:   return 12'h8D0;
      7'h2A:   return 12'h5D3;
      7'h2B:   return 12'h4D8;
      7'h2C:   return 12'h4CD;
      7'h2D:   return 12'h555;
      7'h30:   return 12'hFFF;
      7'h31:   return 12'hBDF;
      7'h32:   return 12'hCCF;
      7'h33:   return 12'hECF;
      7'h34:   return 12'hFBF;
      7'h35:   return 12'hFCE;
      7'h36:   return 12'hFCC;
      7'h37:   return 12'hFDA;
      7'h38:   return 12'hDD9;
      7'h39:   return 12'hCE9;
      7'h3A:   return 12'hBEA;
      7'h3B:   return 12'hBEC;
      7'h3C:   return 12'hBEE;
      7'h3D:   return 12'hBBB;
      7'h40:   return 12'h444;
      7'h41:   return 12'h026;
      7'h42:   return 12'h117;
      7'h43:   return 12'h307;
      7'h44:   return 12'h406;
      7'h45:   return 12'h503;
      7'h46:   return 12'h500;
      7'h47:   return 12'h410;
      7'h48:   return 12'h220;
      7'h49:   return 12'h030;
      7'h4A:   return 12'h040;
      7'h4B:   return 12'h030;
      7'h4C:   return 12'h033;
      7'h50:   return 12'h888;
      7'h51:   return 12'h14A;
      7'h52:   return 12'h33B;
      7'h53:   return 12'h52B;
      7'h54:   return 12'h719;
      7'h55:   return 12'h815;
      7'h56:   return 12'h821;
      7'h57:   return 12'h730;
      7'h58:   return 12'h550;
      7'h59:   return 12'h260;
      7'h5A:   return 12'h160;
      7'h5B:   return 12'h062;
      7'h5C:   return 12'h056;
      7'h60:   return 12'hBBB;
      7'h61:   return 12'h48B;
      7'h62:   return 12'h66B;
      7'h63:   return 12'h95B;
      7'h64:   return 12'hB5B;
      7'h65:   return 12'hB59;
      7'h66:   return 12'hB65;
      7'h67:   return 12'hA71;
      7'h68:   return 12'h880;
      7'h69:   return 12'h6A0;
      7'h6A:   return 12'h4A2;
      7'h6B:   return 12'h3A6;
      7'h6C:   return 12'h39A;
      7'h6D:   return 12'h333;
      7'h70:   return 12'hBBB;
      7'h71:   return 12'h8AB;
      7'h72:   return 12'h99B;
      7'h73:   return 12'hA9B;
      7'h74:   return 12'hB9B;
      7'h75:   return 12'hB9A;
      7'h76:   return 12'hB99;
      7'h77:   return 12'hBA7;
      7'h78:   return 12'hAA7;
      7'h79:   return 12'h9B7;
      7'h7A:   return 12'h8B8;
      7'h7B:   return 12'h8B9;
      7'h7C:   return 12'h8AB;
      7'h7D:   return 12'h888;
      default: return 12'h000;
    endcase
  endfunction

  // Colours 0x10, 0x14, 0x18 and 0x1C are the same as 0x00 and so on.
  function automatic logic [4:0] palette_index(logic [4:0] i);
    return {i[4] & (i[1:0] != '0), i[3:0]};
  endfunction

  typedef enum logic [3:0] {
    StClear, StIdle, StDot, StTile, StAttr, StLow, StHigh, StScan, StScanMore, StSlot, StSlotLow,
    StSlotHigh, StMerge, StMergeNext
  } state_e;

  state_e state_q;

  ///////////////
  // Registers //
  ///////////////

  logic [7:0]  ctrl_q, mask_q, latch_q, buffer_q, sprite_addr_q;
  logic        vblank_q, hit_q, overflow_q, second_q, suppress_q;
  logic [14:0] v_q, t_q;
  logic [2:0]  fine_q;
  logic [8:0]  line_q, dot_q;
  logic        odd_q, moved_q;
  logic [23:0] time_q;
  logic [1:0]  left_q;                 // pixels of this cycle
  logic [5:0]  walk_q;                 // for the reset, and through the sprites

  logic        rendering, picture_line, active_line, tall;
  assign rendering    = mask_q[3] | mask_q[4];
  assign picture_line = (line_q < 9'd240);
  assign active_line  = picture_line | (line_q == PreLine);
  assign tall         = ctrl_q[5];
  assign nmi_o        = vblank_q & ctrl_q[7];
  assign ready_o      = (state_q == StIdle);
  assign vram_palette_o = (v_q[13:8] == 6'h3F);
  assign vram_addr_o    = v_q[13:0];

  function automatic logic [14:0] next_x(logic [14:0] v);
    return (v[4:0] == '1) ? {v[14:11], ~v[10], v[9:5], 5'd0} : v + 15'd1;
  endfunction
  function automatic logic [14:0] next_y(logic [14:0] v);
    if (v[14:12] != '1) return v + 15'h1000;
    if (v[9:5] == 5'd29) return {3'd0, ~v[11], v[10], 5'd0, v[4:0]};
    return {3'd0, v[11:10], v[9:5] + 5'd1, v[4:0]};
  endfunction

  /////////////
  // Sprites //
  /////////////

  logic [31:0] sprites [64];           // vertical place, tile, attributes, horizontal place
  logic [31:0] sprite, sprite_new;
  logic [3:0]  sprite_we;
  logic [5:0]  sprite_idx;
  logic [7:0]  sprite_byte;

  logic [5:0]  slots [8];
  logic [3:0]  count_q, slot_q;
  logic [1:0]  step_q;                 // the chip's mistake when it looks for a ninth sprite
  logic        slot_used, found;
  logic [8:0]  distance;
  logic [7:0]  scan_y;

  assign slot_used = (slot_q < count_q);

  always_comb begin
    unique case (state_q)
      StClear, StScan, StScanMore: sprite_idx = walk_q;
      StSlot:                      sprite_idx = slots[slot_q[2:0]];
      default:                     sprite_idx = sprite_addr_q[7:2];
    endcase
    sprite_we  = '0;
    sprite_new = {4{reg_wdata_i}};
    if (state_q == StClear) begin
      sprite_we  = '1;
      sprite_new = '0;
    end else if (dma_we_i || (reg_we_i && reg_addr_i == 3'd4)) begin
      sprite_we = 4'd1 << sprite_addr_q[1:0];
    end
  end
  assign sprite = sprites[sprite_idx];
  always_ff @(posedge clk_i) begin
    for (int unsigned i = 0; i < 4; i++) begin
      if (sprite_we[i]) sprites[sprite_idx][8*i+:8] <= sprite_new[8*i+:8];
    end
  end
  always_comb begin
    unique case (sprite_addr_q[1:0])
      2'd0:    sprite_byte = sprite[7:0];
      2'd1:    sprite_byte = sprite[15:8];
      2'd2:    sprite_byte = sprite[23:16] & 8'hE3;
      default: sprite_byte = sprite[31:24];
    endcase
    scan_y = sprite[7:0];
    if (state_q == StScanMore) begin
      unique case (step_q)
        2'd1:    scan_y = sprite[15:8];
        2'd2:    scan_y = sprite[23:16];
        2'd3:    scan_y = sprite[31:24];
        default: ;
      endcase
    end
  end
  assign distance = line_q - {1'b0, scan_y};
  assign found    = (distance[8:4] == '0) & (tall | ~distance[3]);

  // Its patterns
  logic [3:0]  row;
  logic [13:0] slot_addr, slot_addr_q;
  logic [7:0]  slot_x_q, low_q;
  logic [3:0]  slot_tag_q;             // sprite 0, behind the picture, colours
  logic        slot_flip_q, bank_new_q;

  always_comb begin
    row = distance[3:0];
    if (sprite[23]) row = {tall & ~row[3], ~row[2:0]};
    if (!slot_used) slot_addr = tall ? 14'h1FF0 : {1'b0, ctrl_q[3], 12'hFF0};
    else if (tall) slot_addr = {1'b0, sprite[8], sprite[15:9], row[3], 1'b0, row[2:0]};
    else slot_addr = {1'b0, ctrl_q[3], sprite[15:8], 1'b0, row[2:0]};
  end

  // The pixels of the sprites on the next line, 8 in a word: 1:0 pixel, 3:2 colours, 4 behind, 5 sprite 0
  typedef logic [7:0][5:0] cells_t;
  cells_t      cells [32];
  cells_t      cell_word, cell_new;
  logic [31:0] cell_valid_q;           // the others are empty
  logic [4:0]  cell_idx;
  logic        cell_we;
  logic [15:0] merge_low_q, merge_high_q;   // the sprite's patterns at their place in two words

  function automatic logic [7:0] flip(logic [7:0] bits, logic yes);
    logic [7:0] other;
    for (int unsigned i = 0; i < 8; i++) other[i] = bits[7-i];
    return yes ? other : bits;
  endfunction

  assign cell_we  = (state_q inside {StMerge, StMergeNext});
  assign cell_idx = (state_q == StDot) ? 5'((dot_q - 9'd1) >> 3) : slot_x_q[7:3];

  always_comb begin
    cell_word = cells[cell_idx];
    if (!cell_valid_q[cell_idx]) cell_word = '0;
    cell_new = cell_word;
    for (int unsigned i = 0; i < 8; i++) begin
      if (cell_word[i][1:0] == '0 && {merge_high_q[15-i], merge_low_q[15-i]} != '0) begin
        cell_new[i] = {slot_tag_q, merge_high_q[15-i], merge_low_q[15-i]};
      end
    end
  end
  always_ff @(posedge clk_i) begin
    if (cell_we) cells[cell_idx] <= cell_new;
  end

  /////////////
  // Drawing //
  /////////////

  logic [15:0]     tile_low_q, tile_high_q;       // the tile that is shown, and the next one
  logic [1:0][1:0] tile_colours_q;                // 1: the one that is shown
  logic [7:0]      tile_q;
  logic [1:0]      attr_q;

  logic [7:0][4:0] group, draw_q;
  logic [2:0]      draw_place_q;
  logic [4:0]      draw_column_q;
  logic [7:0]      draw_line_q;
  logic            draw_busy_q, draw_start, draw_ready;
  logic            show_tiles, show_sprites, edge_left, hit_found;
  logic [2:0]      hit_place;
  logic [8:0]      hit_dot_q;
  logic            hit_wait_q;

  assign edge_left    = (dot_q[8:3] == '0);
  assign show_tiles   = mask_q[3] & (~edge_left | mask_q[1]);
  assign show_sprites = mask_q[4] & (~edge_left | mask_q[2]);

  always_comb begin
    hit_found = 1'b0;
    hit_place = '0;
    for (int i = 7; i >= 0; i--) begin
      logic [3:0] at;
      logic [1:0] dot;
      logic [5:0] over;
      at   = {1'b0, fine_q} + 4'(i);
      dot  = show_tiles ? {tile_high_q[4'd15 - at], tile_low_q[4'd15 - at]} : 2'd0;
      over = show_sprites ? cell_word[i] : '0;
      group[i] = (dot == '0) ? '0 : {1'b0, tile_colours_q[~at[3]], dot};
      if (over[1:0] != '0 && (dot == '0 || !over[4])) group[i] = {1'b1, over[3:0]};
      if (over[1:0] != '0 && over[5] && dot != '0 && !(cell_idx == '1 && i == 7)) begin
        hit_found = 1'b1;
        hit_place = 3'(i);
      end
      // Without tiles and sprites, the first colour, or the one that v points to
      if (!rendering) group[i] = vram_palette_o ? palette_index(v_q[4:0]) : '0;
    end
  end

  logic [5:0] colours [32];
  logic [4:0] colour_idx;
  logic [5:0] colour_now, colour_grey;
  logic       colour_we;

  always_comb begin
    colour_idx = palette_index(v_q[4:0]);
    if (draw_busy_q) colour_idx = draw_q[0];
    if (state_q == StClear) colour_idx = walk_q[4:0];
  end
  assign colour_we   = (state_q == StClear) | (reg_we_i & (reg_addr_i == 3'd7) & vram_palette_o);
  assign colour_now  = colours[colour_idx];
  assign colour_grey = colour_now & (mask_q[0] ? 6'h30 : 6'h3F);
  always_ff @(posedge clk_i) begin
    if (colour_we) colours[colour_idx] <= (state_q == StClear) ? 6'h0F : reg_wdata_i[5:0];
  end

  // One register before the pixels leave
  logic pix_last;
  assign draw_ready = ~pix_valid_o | pix_ready_i;
  assign pix_last   = draw_busy_q & draw_ready & (draw_place_q == '1);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      draw_q        <= '0;
      draw_place_q  <= '0;
      draw_column_q <= '0;
      draw_line_q   <= '0;
      draw_busy_q   <= 1'b0;
      pix_valid_o   <= 1'b0;
      pix_y_o       <= '0;
      pix_x_o       <= '0;
      pix_rgb_o     <= '0;
    end else begin
      if (draw_ready) begin
        pix_valid_o <= draw_busy_q;
        pix_y_o     <= draw_line_q;
        pix_x_o     <= {1'b0, draw_column_q, draw_place_q} + 9'd32;
        pix_rgb_o   <= colour({mask_q[7:5] != '0, colour_grey});
      end
      if (draw_busy_q && draw_ready) begin
        draw_q       <= {5'd0, draw_q[7:1]};
        draw_place_q <= draw_place_q + 3'd1;
        if (pix_last) draw_busy_q <= 1'b0;
      end
      if (draw_start) begin
        draw_q        <= group;
        draw_column_q <= cell_idx;
        draw_line_q   <= line_q[7:0];
        draw_busy_q   <= 1'b1;
      end
    end
  end

  assign idle_o = ready_o & ~draw_busy_q & ~moved_q;

  //////////////
  // Sequence //
  //////////////

  // What happens at this pixel
  logic       first_of_8, at_tile, at_draw, at_vblank, at_scan, wait_draw;
  logic [3:0] skip;                    // that many pixels, with nothing to do in them
  logic       go_on;                   // to the next pixel or pixels
  logic       wrap;

  assign first_of_8 = (dot_q[2:0] == 3'd1);
  assign at_draw    = picture_line & first_of_8 & (dot_q < 9'd256);
  assign at_tile    = active_line & rendering & first_of_8 &
                      ((dot_q < 9'd256) | (dot_q == 9'd321) | (dot_q == 9'd329));
  assign at_scan    = active_line & rendering & (dot_q == 9'd257);
  assign at_vblank  = (line_q == VblankLine) & (dot_q == 9'd1);
  assign wait_draw  = (at_draw | at_vblank) & (draw_busy_q | (at_vblank & pix_valid_o));
  assign draw_start = (state_q == StDot) & at_draw & ~wait_draw;
  assign frame_o    = (state_q == StDot) & at_vblank & ~wait_draw;

  always_comb begin
    skip = 4'd1;
    if (dot_q[2:1] != '0 && dot_q < 9'd336 && !hit_wait_q) begin
      skip = 4'd8 - {1'b0, dot_q[2:0]};
      if (skip > {2'd0, left_q}) skip = {2'd0, left_q};
    end
  end
  // The last pixel of a line. One is left out in every other picture.
  assign wrap  = (dot_q == 9'd340) | ((dot_q == 9'd339) & (line_q == PreLine) & odd_q & rendering);

  always_comb begin
    unique case (state_q)
      StDot:       go_on = ~wait_draw & ~at_tile & ~at_scan;
      StHigh:      go_on = mem_ready_i;
      StSlot:      go_on = ~slot_used & ~watched_i;
      StSlotLow:   go_on = ~slot_used & (slot_q == 4'd7);
      StMerge:     go_on = (slot_q == 4'd7) & ((slot_x_q[7:3] == '1) | (slot_x_q[2:0] == '0));
      StMergeNext: go_on = (slot_q == 4'd7);
      default:     go_on = 1'b0;
    endcase
  end

  // The memory
  always_comb begin
    mem_valid_o = 1'b1;
    unique case (state_q)
      StTile:  mem_addr_o = {2'b10, v_q[11:0]};
      StAttr:  mem_addr_o = {2'b10, v_q[11:10], 4'b1111, v_q[9:7], v_q[4:2]};
      StLow: begin
        // Reading the attributes can change the banks as well.
        mem_addr_o  = {1'b0, ctrl_q[4], tile_q, 1'b0, v_q[14:12]};
        mem_valid_o = ~bank_new_q;
      end
      StHigh:  mem_addr_o = {1'b0, ctrl_q[4], tile_q, 1'b1, v_q[14:12]};
      default: begin
        mem_addr_o  = slot_addr_q | ((state_q == StSlotHigh) ? 14'h0008 : 14'h0000);
        // Even the useless read can change the banks of a cartridge. Give it a clock for that.
        mem_valid_o = ((state_q == StSlotLow) & slot_used & ~bank_new_q) | (state_q == StSlotHigh);
      end
    endcase
    if (state_q == StDot || state_q == StIdle) mem_valid_o = 1'b0;
  end

  // The address bus: the time is that of the real access.
  logic       reg_memory;
  logic [7:0] watch_after;
  assign reg_memory = (reg_we_i | reg_re_i) & (reg_addr_i == 3'd7) & ~vram_palette_o;

  always_comb begin
    watch_o      = (mem_valid_o & mem_ready_i) | reg_memory | moved_q;
    watch_read_o = mem_valid_o | (reg_memory & reg_re_i);
    watch_addr_o = mem_valid_o ? mem_addr_o : v_q[13:0];
    unique case (state_q)
      StAttr:     watch_after = 8'd2;
      StLow:      watch_after = 8'd4;
      StHigh:     watch_after = 8'd6;
      StSlot:     watch_after = {2'd0, slot_q[2:0], 3'd0};
      StSlotLow:  watch_after = {2'd0, slot_q[2:0], 3'd4};
      StSlotHigh: watch_after = {2'd0, slot_q[2:0], 3'd6};
      default:    watch_after = '0;
    endcase
    // Before the patterns of a sprite, the chip reads a tile that it does not need. Without a sprite, it also reads
    // patterns.
    if (state_q == StSlot) begin
      watch_o      = 1'b1;
      watch_read_o = 1'b1;
      watch_addr_o = {2'b10, v_q[11:0]};
    end
    if (state_q == StSlotLow && !slot_used) begin
      watch_o      = 1'b1;
      watch_addr_o = slot_addr_q;
    end
  end
  assign watch_time_o = time_q + {16'd0, watch_after};

  logic [15:0] low_placed, high_placed;
  assign low_placed  = {flip(low_q, slot_flip_q), 8'd0} >> slot_x_q[2:0];
  assign high_placed = {flip(mem_rdata_i, slot_flip_q), 8'd0} >> slot_x_q[2:0];

  // Registers for the CPU
  logic [7:0] status;
  assign status = {vblank_q, hit_q, overflow_q, latch_q[4:0]};
  always_comb begin
    unique case (reg_addr_i)
      3'd2:    reg_rdata_o = status;
      3'd4:    reg_rdata_o = sprite_byte;
      3'd7:    reg_rdata_o = vram_palette_o ? {latch_q[7:6], colour_grey} : buffer_q;
      default: reg_rdata_o = latch_q;
    endcase
  end

  always_ff @(posedge clk_i) begin
    if (state_q == StScan && found) slots[count_q[2:0]] <= walk_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q        <= StClear;
      ctrl_q         <= '0;
      mask_q         <= '0;
      latch_q        <= '0;
      buffer_q       <= '0;
      sprite_addr_q  <= '0;
      vblank_q       <= 1'b0;
      hit_q          <= 1'b0;
      overflow_q     <= 1'b0;
      second_q       <= 1'b0;
      suppress_q     <= 1'b0;
      v_q            <= '0;
      t_q            <= '0;
      fine_q         <= '0;
      line_q         <= '0;
      dot_q          <= '0;
      odd_q          <= 1'b0;
      moved_q        <= 1'b0;
      time_q         <= '0;
      left_q         <= '0;
      walk_q         <= '0;
      count_q        <= '0;
      slot_q         <= '0;
      step_q         <= '0;
      slot_addr_q    <= '0;
      slot_x_q       <= '0;
      slot_tag_q     <= '0;
      slot_flip_q    <= 1'b0;
      bank_new_q     <= 1'b0;
      low_q          <= '0;
      merge_low_q    <= '0;
      merge_high_q   <= '0;
      cell_valid_q   <= '0;
      tile_low_q     <= '0;
      tile_high_q    <= '0;
      tile_colours_q <= '0;
      tile_q         <= '0;
      attr_q         <= '0;
      hit_dot_q      <= '0;
      hit_wait_q     <= 1'b0;
    end else begin
      moved_q    <= 1'b0;
      bank_new_q <= watched_i & ((state_q == StSlot) | ((state_q == StAttr) & mem_ready_i));

      unique case (state_q)
        StClear: begin
          walk_q <= walk_q + 6'd1;
          if (walk_q == '1) state_q <= StIdle;
        end
        StIdle: begin
          if (tick_i) begin
            state_q <= StDot;
            left_q  <= 2'd3;
          end
        end
        StDot: begin
          if (!wait_draw) begin
            if (picture_line && hit_wait_q && dot_q >= hit_dot_q) begin
              hit_q      <= 1'b1;
              hit_wait_q <= 1'b0;
            end
            if (draw_start && rendering && hit_found && !hit_q && !hit_wait_q) begin
              hit_wait_q <= 1'b1;
              hit_dot_q  <= {1'b0, cell_idx, hit_place} + 9'd1;
            end
            if (at_vblank) begin
              vblank_q   <= vblank_q | ~suppress_q;
              suppress_q <= 1'b0;
            end
            if (line_q == PreLine && dot_q == 9'd1) begin
              vblank_q   <= 1'b0;
              hit_q      <= 1'b0;
              overflow_q <= 1'b0;
              hit_wait_q <= 1'b0;
            end
            if (picture_line && dot_q == 9'd257) cell_valid_q <= '0;
            if (active_line && rendering) begin
              if (dot_q == 9'd256) v_q <= next_y(v_q);
              if (dot_q == 9'd280 && line_q == PreLine) begin
                {v_q[14:11], v_q[9:5]} <= {t_q[14:11], t_q[9:5]};
              end
            end
            if (at_tile) state_q <= StTile;
            if (at_scan) begin
              {v_q[10], v_q[4:0]} <= {t_q[10], t_q[4:0]};
              sprite_addr_q       <= '0;
              cell_valid_q        <= '0;
              walk_q              <= '0;
              count_q             <= '0;
              slot_q              <= '0;
              step_q              <= '0;
              state_q             <= picture_line ? StScan : StSlot;
            end
          end
        end

        StTile: begin
          tile_q <= mem_rdata_i;
          if (mem_ready_i) state_q <= StAttr;
        end
        StAttr: begin
          unique case ({v_q[6], v_q[1]})
            2'd0:    attr_q <= mem_rdata_i[1:0];
            2'd1:    attr_q <= mem_rdata_i[3:2];
            2'd2:    attr_q <= mem_rdata_i[5:4];
            default: attr_q <= mem_rdata_i[7:6];
          endcase
          if (mem_ready_i) state_q <= StLow;
        end
        StLow: begin
          low_q <= mem_rdata_i;
          if (mem_ready_i) state_q <= StHigh;
        end
        StHigh: begin
          if (mem_ready_i) begin
            tile_low_q     <= {tile_low_q[7:0], low_q};
            tile_high_q    <= {tile_high_q[7:0], mem_rdata_i};
            tile_colours_q <= {tile_colours_q[0], attr_q};
            v_q            <= next_x(v_q);
          end
        end

        StScan: begin
          walk_q <= walk_q + 6'd1;
          if (found) count_q <= count_q + 4'd1;
          if (walk_q == '1) state_q <= StSlot;
          else if (found && count_q == 4'd7) state_q <= StScanMore;
        end
        StScanMore: begin
          walk_q <= walk_q + 6'd1;
          step_q <= step_q + 2'd1;
          if (found) overflow_q <= 1'b1;
          if (found || walk_q == '1) state_q <= StSlot;
        end
        StSlot: begin
          slot_addr_q <= slot_addr;
          slot_x_q    <= sprite[31:24];
          slot_tag_q  <= {slots[slot_q[2:0]] == '0, sprite[21], sprite[17:16]};
          slot_flip_q <= sprite[22];
          if (slot_used || watched_i) state_q <= StSlotLow;
        end
        StSlotLow: begin
          low_q <= mem_rdata_i;
          if (!slot_used) begin
            slot_q  <= slot_q + 4'd1;
            state_q <= StSlot;
          end else if (mem_ready_i) begin
            state_q <= StSlotHigh;
          end
        end
        StSlotHigh: begin
          merge_low_q  <= low_placed;
          merge_high_q <= high_placed;
          if (mem_ready_i) state_q <= StMerge;
        end
        StMerge: begin
          cell_valid_q[cell_idx] <= 1'b1;
          merge_low_q            <= {merge_low_q[7:0], 8'd0};
          merge_high_q           <= {merge_high_q[7:0], 8'd0};
          slot_x_q[7:3]          <= slot_x_q[7:3] + 5'd1;
          if (slot_x_q[7:3] != '1 && slot_x_q[2:0] != '0) begin
            state_q <= StMergeNext;
          end else begin
            slot_q  <= slot_q + 4'd1;
            state_q <= StSlot;
          end
        end
        StMergeNext: begin
          cell_valid_q[cell_idx] <= 1'b1;
          slot_q                 <= slot_q + 4'd1;
          state_q                <= StSlot;
        end
        default: state_q <= StClear;
      endcase

      if (go_on) begin
        time_q  <= time_q + {20'd0, skip};
        dot_q   <= dot_q + {5'd0, skip};
        left_q  <= left_q - skip[1:0];
        state_q <= (left_q == skip[1:0]) ? StIdle : StDot;
        if (wrap) begin
          dot_q  <= '0;
          line_q <= line_q + 9'd1;
          if (line_q == PreLine) begin
            line_q <= '0;
            odd_q  <= ~odd_q;
          end
        end
      end

      //////////////////////////
      // Accesses by the host //
      //////////////////////////

      if (dma_we_i) sprite_addr_q <= sprite_addr_q + 8'd1;
      if (reg_we_i || reg_re_i) latch_q <= reg_we_i ? reg_wdata_i : reg_rdata_o;
      if (reg_re_i && reg_addr_i == 3'd2) begin
        // Reading it just before it is set means that it is never set in this picture.
        if (at_vblank) suppress_q <= 1'b1;
        vblank_q <= 1'b0;
        second_q <= 1'b0;
      end
      if (reg_re_i && reg_addr_i == 3'd7) buffer_q <= vram_rdata_i;
      if (reg_we_i) begin
        unique case (reg_addr_i)
          3'd0: begin
            ctrl_q     <= reg_wdata_i;
            t_q[11:10] <= reg_wdata_i[1:0];
          end
          3'd1: mask_q        <= reg_wdata_i;
          3'd3: sprite_addr_q <= reg_wdata_i;
          3'd4: sprite_addr_q <= sprite_addr_q + 8'd1;
          3'd5: begin
            second_q <= ~second_q;
            if (!second_q) {t_q[4:0], fine_q} <= reg_wdata_i;
            else {t_q[9:5], t_q[14:12]} <= reg_wdata_i;
          end
          3'd6: begin
            second_q <= ~second_q;
            if (!second_q) begin
              t_q[14:8] <= {1'b0, reg_wdata_i[5:0]};
            end else begin
              t_q[7:0] <= reg_wdata_i;
              v_q      <= {t_q[14:8], reg_wdata_i};
              moved_q  <= 1'b1;
            end
          end
          default: ;
        endcase
      end
      if ((reg_we_i || reg_re_i) && reg_addr_i == 3'd7) begin
        if (rendering && active_line) begin
          v_q <= next_y(next_x(v_q));
        end else begin
          v_q     <= v_q + (ctrl_q[2] ? 15'd32 : 15'd1);
          moved_q <= 1'b1;
        end
      end
    end
  end

  logic unused;
  assign unused = ^{ctrl_q[6], ctrl_q[1:0]};

endmodule
