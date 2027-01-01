// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The boards of NES cartridges: which part of the memory the CPU and the picture unit see, and the interrupts of
// some boards.
//
// cfg_i: 3:0 board, 5:4 nametables (0 horizontal, 1 vertical, 2 four of them), 6 pattern RAM and no pattern ROM,
//   9:7 log2 of the program's banks of 8 KB, 13:10 log2 of the patterns' banks of 1 KB

module nes_cart (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [15:0] cfg_i,
  input  logic        tick_i,          // one cycle of the CPU
  output logic        irq_o,

  // The CPU, from 0x6000. The answer is valid at once.
  input  logic [15:0] addr_i,
  input  logic        we_i,            // a write to addr_i. Also when the memory gets it
  input  logic [7:0]  wdata_i,
  output logic        open_o,          // nothing is there to read
  output logic        writable_o,      // and the board lets the CPU write
  output logic [20:0] mem_addr_o,

  // The picture unit. The answer is valid one clock after a change of the banks.
  input  logic [13:0] video_addr_i,
  output logic        video_writable_o,
  output logic [20:0] video_mem_addr_o,

  // What the picture unit has on its address bus: at every fetch, and when its address register changes
  input  logic        watch_i,
  input  logic        watch_read_i,    // it has read there
  input  logic [13:0] watch_addr_i,
  input  logic [23:0] watch_time_i,    // in pixels
  output logic        watches_o        // this board depends on it
);

  typedef enum logic [3:0] {
    BdNrom, BdMmc1, BdUxrom, BdCnrom, BdMmc3, BdAxrom, BdMmc2, BdMmc4, BdColorDreams, BdBnrom,
    BdNina, BdGxrom, BdCamerica, BdFme7
  } board_e;

  typedef enum logic [2:0] {NtHorizontal, NtVertical, NtFour, NtLow, NtHigh} nametables_e;

  board_e      board;
  nametables_e fixed;
  logic        four, ram_patterns;
  logic [5:0]  prg_mask;
  logic [8:0]  chr_mask;

  assign board        = board_e'(cfg_i[3:0]);
  assign fixed        = nametables_e'({1'b0, cfg_i[5:4]});
  assign four         = (fixed == NtFour);
  assign ram_patterns = cfg_i[6];
  assign prg_mask     = 6'((7'd1 << cfg_i[9:7]) - 7'd1);
  assign chr_mask     = 9'((10'd1 << cfg_i[13:10]) - 10'd1);
  assign watches_o    = (board inside {BdMmc3, BdMmc2, BdMmc4});

  ///////////////
  // Registers //
  ///////////////

  logic [7:0][7:0] r_q;                // the banks of the boards that have many
  logic [7:0]      bank_q, select_q, chr0_q, chr1_q, prg_q;
  logic [4:0]      control_q;
  logic [3:0]      shift_q;
  logic [2:0]      shift_count_q;
  logic            wrote_q, wrote_last_q;
  logic [1:0]      latch_q;
  logic            nametable_set_q, nametable_q;   // chosen by a register
  logic [3:0]      command_q;
  logic [7:0]      low_bank_q;                     // of the FME-7, at 0x6000

  logic reg_we;
  assign reg_we = we_i & addr_i[15];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      r_q             <= {8'd1, 8'd0, 8'd7, 8'd6, 8'd5, 8'd4, 8'd2, 8'd0};
      bank_q          <= '0;
      select_q        <= '0;
      chr0_q          <= '0;
      chr1_q          <= '0;
      prg_q           <= '0;
      control_q       <= 5'h0C;
      shift_q         <= '0;
      shift_count_q   <= '0;
      wrote_q         <= 1'b0;
      wrote_last_q    <= 1'b0;
      latch_q         <= '1;
      nametable_set_q <= 1'b0;
      nametable_q     <= 1'b0;
      command_q       <= '0;
      low_bank_q      <= '0;
    end else begin
      if (tick_i) begin
        wrote_last_q <= wrote_q;
        wrote_q      <= 1'b0;
      end
      if (reg_we) wrote_q <= 1'b1;

      if (we_i && !addr_i[15] && board == BdNina) begin
        for (int unsigned i = 0; i < 3; i++) begin
          if (addr_i[12:0] == 13'h1FFD + 13'(i)) r_q[i] <= wdata_i;
        end
      end

      if (reg_we) begin
        unique case (board)
          BdUxrom, BdCnrom, BdAxrom, BdColorDreams, BdBnrom, BdGxrom: bank_q <= wdata_i;
          BdCamerica: begin
            if (addr_i[14:12] == 3'd1) {nametable_set_q, nametable_q} <= {1'b1, wdata_i[4]};
            if (addr_i[14]) bank_q <= wdata_i;
          end
          BdMmc2, BdMmc4: begin
            for (int unsigned i = 0; i < 5; i++) begin
              if (addr_i[14:12] == 3'(i + 2)) r_q[i] <= wdata_i;
            end
            if (addr_i[14:12] == 3'd7) {nametable_set_q, nametable_q} <= {1'b1, wdata_i[0]};
          end
          BdMmc1: begin
            // One bit at a time. The second of two writes in a row does not count.
            if (!wrote_last_q) begin
              if (wdata_i[7]) begin
                shift_count_q  <= '0;
                control_q[3:2] <= 2'b11;
              end else if (shift_count_q != 3'd4) begin
                shift_q       <= {wdata_i[0], shift_q[3:1]};
                shift_count_q <= shift_count_q + 3'd1;
              end else begin
                shift_count_q <= '0;
                unique case (addr_i[14:13])
                  2'd0:    control_q <= {wdata_i[0], shift_q};
                  2'd1:    chr0_q    <= {3'd0, wdata_i[0], shift_q};
                  2'd2:    chr1_q    <= {3'd0, wdata_i[0], shift_q};
                  default: prg_q     <= {3'd0, wdata_i[0], shift_q};
                endcase
              end
            end
          end
          BdMmc3: begin
            if (addr_i[14:13] == 2'd0 && !addr_i[0]) select_q <= wdata_i;
            if (addr_i[14:13] == 2'd0 && addr_i[0]) begin
              for (int unsigned i = 0; i < 8; i++) begin
                if (select_q[2:0] == 3'(i)) r_q[i] <= wdata_i;
              end
            end
            if (addr_i[14:13] == 2'd1 && !addr_i[0]) begin
              {nametable_set_q, nametable_q} <= {1'b1, wdata_i[0]};
            end
          end
          BdFme7: begin
            if (addr_i[14:13] == 2'd0) command_q <= wdata_i[3:0];
            if (addr_i[14:13] == 2'd1) begin
              for (int unsigned i = 0; i < 8; i++) begin
                if (command_q == 4'(i)) r_q[i] <= wdata_i;
              end
              unique case (command_q)
                4'h8:    low_bank_q <= wdata_i;
                4'h9:    chr0_q     <= wdata_i;
                4'hA:    chr1_q     <= wdata_i;
                4'hB:    prg_q      <= wdata_i;
                4'hC:    select_q   <= wdata_i;
                default: ;
              endcase
            end
          end
          default: ;
        endcase
      end

      // The patterns of tiles 0xFD and 0xFE switch the banks of the MMC2 and MMC4, once they have been read.
      if (watch_i && watch_read_i && (board inside {BdMmc2, BdMmc4}) &&
          watch_addr_i[11:6] == 6'h3F) begin
        if (watch_addr_i[3] &&
            (watch_addr_i[2:0] == '0 || watch_addr_i[12] || board == BdMmc4)) begin
          if (watch_addr_i[5:4] == 2'd1) latch_q[watch_addr_i[12]] <= 1'b0;
          if (watch_addr_i[5:4] == 2'd2) latch_q[watch_addr_i[12]] <= 1'b1;
        end
      end
    end
  end

  ///////////
  // Banks //
  ///////////

  logic [3:0][5:0] prg, prg_bank_q;
  logic [7:0][8:0] chr, chr_bank_q;
  nametables_e     nametables;
  logic            chosen;             // the nametables, by a register
  logic [4:0]      outer;
  logic [7:0]      r0, r1, half0, half1;

  assign outer = (cfg_i[9:7] == 3'd6) ? {chr0_q[4], 4'd0} : '0;
  assign half0 = latch_q[0] ? r_q[2] : r_q[1];
  assign half1 = latch_q[1] ? r_q[4] : r_q[3];
  assign r0    = {r_q[0][7:1], 1'b0};
  assign r1    = {r_q[1][7:1], 1'b0};

  function automatic logic [3:0][5:0] prg16(logic [4:0] low, logic [4:0] high);
    return {high, 1'b1, high, 1'b0, low, 1'b1, low, 1'b0};
  endfunction
  function automatic logic [3:0][5:0] prg32(logic [3:0] bank);
    return {bank, 2'd3, bank, 2'd2, bank, 2'd1, bank, 2'd0};
  endfunction
  // Two halves of 4 KB each
  function automatic logic [7:0][8:0] chr4(logic [6:0] low, logic [6:0] high);
    logic [7:0][8:0] all;
    for (int unsigned i = 0; i < 4; i++) begin
      all[i]     = {low, 2'(i)};
      all[i + 4] = {high, 2'(i)};
    end
    return all;
  endfunction
  function automatic logic [7:0][8:0] chr8(logic [5:0] bank);
    return chr4({bank, 1'b0}, {bank, 1'b1});
  endfunction

  assign chosen = (board inside {BdMmc3, BdMmc2, BdMmc4}) & nametable_set_q & ~four;

  always_comb begin
    prg        = prg32(4'd0);
    chr        = chr8(6'd0);
    nametables = fixed;
    if (chosen) nametables = nametable_q ? NtHorizontal : NtVertical;
    unique case (board)
      BdUxrom: prg = prg16(bank_q[4:0], '1);
      BdCnrom: chr = chr8(bank_q[5:0]);
      BdAxrom: begin
        prg        = prg32({1'b0, bank_q[2:0]});
        nametables = bank_q[4] ? NtHigh : NtLow;
      end
      BdMmc1: begin
        unique case (control_q[3:2])
          2'd2:    prg = prg16(outer, outer | {1'b0, prg_q[3:0]});
          2'd3:    prg = prg16(outer | {1'b0, prg_q[3:0]}, outer | 5'h0F);
          default: prg = prg32(outer[4:1] | {1'b0, prg_q[3:1]});
        endcase
        chr = chr8({2'd0, chr0_q[4:1]});
        if (control_q[4]) chr = chr4({2'd0, chr0_q[4:0]}, {2'd0, chr1_q[4:0]});
        if (!four) begin
          unique case (control_q[1:0])
            2'd0:    nametables = NtLow;
            2'd1:    nametables = NtHigh;
            2'd2:    nametables = NtVertical;
            default: nametables = NtHorizontal;
          endcase
        end
      end
      BdMmc3: begin
        prg = {6'h3F, 6'h3E, r_q[7][5:0], r_q[6][5:0]};
        if (select_q[6]) prg = {6'h3F, r_q[6][5:0], r_q[7][5:0], 6'h3E};
        chr = {1'b0, r_q[5], 1'b0, r_q[4], 1'b0, r_q[3], 1'b0, r_q[2],
               1'b0, r1 | 8'd1, 1'b0, r1, 1'b0, r0 | 8'd1, 1'b0, r0};
        if (select_q[7]) chr = {chr[3:0], chr[7:4]};
      end
      BdMmc2: begin
        prg = {6'h3F, 6'h3E, 6'h3D, 2'd0, r_q[0][3:0]};
        chr = chr4({2'd0, half0[4:0]}, {2'd0, half1[4:0]});
      end
      BdMmc4: begin
        prg = prg16({1'b0, r_q[0][3:0]}, '1);
        chr = chr4({2'd0, half0[4:0]}, {2'd0, half1[4:0]});
      end
      BdColorDreams: begin
        prg = prg32({2'd0, bank_q[1:0]});
        chr = chr8({2'd0, bank_q[7:4]});
      end
      BdGxrom: begin
        prg = prg32({2'd0, bank_q[5:4]});
        chr = chr8({4'd0, bank_q[1:0]});
      end
      BdBnrom: prg = prg32(bank_q[3:0]);
      BdNina: begin
        prg = prg32({3'd0, r_q[0][0]});
        chr = chr4({3'd0, r_q[1][3:0]}, {3'd0, r_q[2][3:0]});
      end
      BdFme7: begin
        prg = {6'h3F, prg_q[5:0], chr1_q[5:0], chr0_q[5:0]};
        for (int unsigned i = 0; i < 8; i++) chr[i] = {1'b0, r_q[i]};
        if (!four) begin
          unique case (select_q[1:0])
            2'd0:    nametables = NtVertical;
            2'd1:    nametables = NtHorizontal;
            2'd2:    nametables = NtLow;
            default: nametables = NtHigh;
          endcase
        end
      end
      BdCamerica: begin
        prg = prg16({1'b0, bank_q[3:0]}, '1);
        if (nametable_set_q) nametables = nametable_q ? NtHigh : NtLow;
      end
      default: ;
    endcase
  end

  // Registers, because the way through the banks to the cache would be long
  logic [3:0][1:0] nt_bank_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      prg_bank_q <= '0;
      chr_bank_q <= '0;
      nt_bank_q  <= '0;
    end else begin
      for (int unsigned i = 0; i < 4; i++) prg_bank_q[i] <= prg[i] & prg_mask;
      for (int unsigned i = 0; i < 8; i++) chr_bank_q[i] <= chr[i] & chr_mask;
      unique case (nametables)
        NtHorizontal: nt_bank_q <= {2'd1, 2'd1, 2'd0, 2'd0};
        NtVertical:   nt_bank_q <= {2'd1, 2'd0, 2'd1, 2'd0};
        NtFour:       nt_bank_q <= {2'd3, 2'd2, 2'd1, 2'd0};
        NtHigh:       nt_bank_q <= {2'd1, 2'd1, 2'd1, 2'd1};
        default:      nt_bank_q <= '0;
      endcase
    end
  end

  logic low_rom;                       // the FME-7 has a part of the program at 0x6000
  assign low_rom    = (board == BdFme7) & ~low_bank_q[6];
  assign open_o     = (board == BdFme7) & ~addr_i[15] & (low_bank_q[7:6] == 2'b01);
  assign writable_o = ~addr_i[15] & ((board != BdFme7) | (low_bank_q[7:6] == 2'b11));

  always_comb begin
    if (addr_i[15]) mem_addr_o = {2'b10, prg_bank_q[addr_i[14:13]], addr_i[12:0]};
    else if (low_rom) mem_addr_o = {2'b10, low_bank_q[5:0] & prg_mask, addr_i[12:0]};
    else mem_addr_o = {8'h03, addr_i[12:0]};

    video_mem_addr_o = {2'b11, chr_bank_q[video_addr_i[12:10]], video_addr_i[9:0]};
    if (ram_patterns) video_mem_addr_o[20:13] = 8'h02;
    if (video_addr_i[13]) begin
      video_mem_addr_o = {9'h002, nt_bank_q[video_addr_i[11:10]], video_addr_i[9:0]};
    end
  end
  assign video_writable_o = video_addr_i[13] | ram_patterns;

  ////////////////
  // Interrupts //
  ////////////////

  // The MMC3 counts lines: how often A12 of the picture unit rises after 10 pixels or more.
  logic [7:0]  line_load_q, line_count_q, line_next;
  logic        line_reload_q, line_on_q, line_irq_q, high_q, line_clock;
  logic [23:0] low_time_q;

  assign line_clock = watch_i & (board == BdMmc3) & watch_addr_i[12] & ~high_q &
                      ((watch_time_i - low_time_q) >= 24'd10);
  assign line_next  = (line_count_q == '0 || line_reload_q) ? line_load_q : line_count_q - 8'd1;

  // The FME-7 counts cycles.
  logic [15:0] cycles_q;
  logic        cycle_irq_q, cycle_irq_on_q, cycle_run_q, cycle_we;
  assign cycle_we = reg_we & (board == BdFme7) & (addr_i[14:13] == 2'd1);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      line_load_q    <= '0;
      line_count_q   <= '0;
      line_reload_q  <= 1'b0;
      line_on_q      <= 1'b0;
      line_irq_q     <= 1'b0;
      high_q         <= 1'b0;
      low_time_q     <= '0;
      cycles_q       <= '0;
      cycle_irq_q    <= 1'b0;
      cycle_irq_on_q <= 1'b0;
      cycle_run_q    <= 1'b0;
    end else begin
      if (watch_i) begin
        high_q <= watch_addr_i[12];
        if (high_q && !watch_addr_i[12]) low_time_q <= watch_time_i;
      end
      if (line_clock) begin
        line_count_q  <= line_next;
        line_reload_q <= 1'b0;
        if (line_next == '0 && line_on_q) line_irq_q <= 1'b1;
      end
      if (reg_we && board == BdMmc3) begin
        unique case ({addr_i[14:13], addr_i[0]})
          3'b100: line_load_q <= wdata_i;
          3'b101: begin
            line_count_q  <= '0;
            line_reload_q <= 1'b1;
          end
          3'b110: begin
            line_on_q  <= 1'b0;
            line_irq_q <= 1'b0;
          end
          3'b111: line_on_q <= 1'b1;
          default: ;
        endcase
      end

      if (tick_i && cycle_run_q) begin
        cycles_q <= cycles_q - 16'd1;
        if (cycles_q == '0) cycle_irq_q <= 1'b1;
      end
      if (cycle_we) begin
        if (command_q == 4'hD) {cycle_run_q, cycle_irq_on_q} <= {wdata_i[7], wdata_i[0]};
        if (command_q == 4'hE) cycles_q[7:0] <= wdata_i;
        if (command_q == 4'hF) cycles_q[15:8] <= wdata_i;
        if (command_q inside {4'hD, 4'hE, 4'hF}) cycle_irq_q <= 1'b0;
      end
    end
  end

  assign irq_o = line_irq_q | (cycle_irq_q & cycle_irq_on_q & cycle_run_q);

  logic unused;
  assign unused = ^{cfg_i[15:14], select_q[5:3], chr0_q[7:6], chr1_q[7:6], prg_q[7:6],
                    half0[7:5], half1[7:5],
                    watch_addr_i[13]};

endmodule
