// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The Commodore 64 (PAL) without its memory: the CPU, the chips, the map of the memory, the cartridge port, and the
// order in which they act. See docs/spec/machines.md.
//
// In each cycle of the machine, first the video chip reads, then the CPU does its access while the video chip draws.
// So one part at a time uses the memory, and how long that takes makes no difference to the machine.
//
// Memory, 2 MB:
//   0x000000  RAM, 64 KB
//   0x01A000  BASIC, 8 KB
//   0x01D000  characters, 4 KB
//   0x01E000  KERNAL, 8 KB
//   0x02D800  colour RAM, 1 KB, of which the lower 4 bits count
//   0x02DF00  RAM of an EasyFlash cartridge, 256 bytes
//   0x100000  cartridge: 64 banks of 8 KB for 0x8000. Banks 64 to 127 of a Magic Desk follow
//   0x180000  cartridge: 64 banks of 8 KB for 0xA000 or 0xE000
//
// cart_i: 2:0 kind, 3 and 4 the lines EXROM and GAME of kind 1 and 2 (1: pulled), 14:8 number of banks - 1
//   Kinds: 0 none, 1 without banks, 2 Ocean, 3 Fun Play, 4 Magic Desk, 5 EasyFlash

module c64_core (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        unlimited_i,    // run as fast as possible
  input  logic        hold_i,         // the machine stands still
  output logic        idle_o,         // it does so now, and nothing uses the memory
  input  logic [15:0] cart_i,
  // 1 for a key that is down: 8 rows (port B) for each column (port A)
  input  logic [63:0] keys_i,
  input  logic [4:0]  joy1_i,         // fire, right, left, down, up
  input  logic [4:0]  joy2_i,
  input  logic        restore_i,      // the key that causes an NMI

  // Accesses as the CPU would make them, while it stands still. Hold until ready.
  input  logic        host_valid_i,
  input  logic        host_we_i,
  input  logic [15:0] host_addr_i,
  input  logic [7:0]  host_wdata_i,
  output logic        host_ready_o,
  output logic [7:0]  host_rdata_o,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic        mem_we_o,
  output logic [20:0] mem_addr_o,
  output logic [7:0]  mem_wdata_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i,

  output logic        pix_valid_o,
  output logic [7:0]  pix_y_o,
  output logic [8:0]  pix_x_o,
  output logic [11:0] pix_rgb_o,
  input  logic        pix_ready_i,
  output logic        frame_o,

  output logic signed [15:0] audio_o,

  output logic [31:0] time_o,         // cycles since the reset
  output logic        late_o          // the memory was too slow, and time was lost
);

  typedef enum logic [2:0] {StStart, StVideo, StAct, StCpu, StHost} state_e;

  state_e state_q;
  logic   started_q;       // the first cycle has begun
  logic   reg_act;         // the CPU's access reaches a register now

  logic        ce, cpu_we, cpu_sync, irq, nmi;
  logic [15:0] cpu_addr;
  logic [7:0]  cpu_wdata, rdata_q;

  cpu_65xx #(.Cmos(1'b0)) u_cpu (
    .clk_i,
    .rst_ni,
    .ce_i    (ce),
    .rdy_i   (1'b1),
    .irq_i   (irq),
    .nmi_i   (nmi),
    .addr_o  (cpu_addr),
    .we_o    (cpu_we),
    .wdata_o (cpu_wdata),
    .rdata_i (rdata_q),
    .sync_o  (cpu_sync)
  );

  //////////////////
  // Map of a CPU //
  //////////////////

  logic        host_q;                       // the access is the host's
  logic [15:0] addr;
  logic        we;
  logic [7:0]  wdata;

  assign addr  = host_q ? host_addr_i : cpu_addr;
  assign we    = host_q ? host_we_i : cpu_we;
  assign wdata = host_q ? host_wdata_i : cpu_wdata;

  // The port of the 6510. Nothing pulls its bits 3, 6 and 7 up, and bit 5 is the motor of a tape drive.
  logic [7:0] ddr_q, port_q, pins;
  assign pins = (port_q & ddr_q) | (~ddr_q & 8'h17);

  typedef enum logic [2:0] {
    CartNone, CartPlain, CartOcean, CartFunPlay, CartMagicDesk, CartEasyFlash
  } cart_e;

  cart_e      cart;
  logic       exrom_q, game_q, exrom, game, ultimax, loram, hiram, charen;
  logic [6:0] bank_q;

  assign cart    = cart_e'(cart_i[2:0]);
  assign exrom   = exrom_q & (cart != CartNone);
  assign game    = game_q & (cart != CartNone);
  assign ultimax = game & ~exrom;
  assign {charen, hiram, loram} = pins[2:0];

  typedef enum logic [2:0] {
    AtNothing, AtPort, AtRam, AtRom, AtCartLow, AtCartHigh, AtIo
  } at_e;
  at_e at;

  always_comb begin
    at = AtRam;
    if (addr[15:1] == '0) begin
      at = AtPort;
    end else if (ultimax) begin
      unique case (addr[15:12])
        4'h0:       at = AtRam;
        4'h8, 4'h9: at = we ? AtNothing : AtCartLow;
        4'hD:       at = AtIo;
        4'hE, 4'hF: at = we ? AtNothing : AtCartHigh;
        default:    at = AtNothing;
      endcase
    end else begin
      unique case (addr[15:12])
        4'h8, 4'h9: if (!we && exrom && loram && hiram) at = AtCartLow;
        4'hA, 4'hB: begin
          if (!we && exrom && game && hiram) at = AtCartHigh;
          else if (!we && loram && hiram) at = AtRom;
        end
        4'hD: begin
          if ((loram || hiram) && charen) at = AtIo;
          else if ((loram || hiram) && !we) at = AtRom;
        end
        4'hE, 4'hF: if (!we && hiram) at = AtRom;
        default: ;
      endcase
    end
  end

  logic sel_vic, sel_sid, sel_colour, sel_cia1, sel_cia2, sel_slot, sel_slot_ram;
  assign sel_vic      = (at == AtIo) & (addr[11:10] == 2'b00);
  assign sel_sid      = (at == AtIo) & (addr[11:10] == 2'b01);
  assign sel_colour   = (at == AtIo) & (addr[11:10] == 2'b10);
  assign sel_cia1     = (at == AtIo) & (addr[11:8] == 4'hC);
  assign sel_cia2     = (at == AtIo) & (addr[11:8] == 4'hD);
  assign sel_slot     = (at == AtIo) & (addr[11:9] == 3'b111);
  assign sel_slot_ram = sel_slot & addr[8] & (cart == CartEasyFlash);

  logic        own_needed;                   // the access goes to the memory
  logic [20:0] own_addr;

  always_comb begin
    own_needed = (at inside {AtRam, AtRom, AtCartLow, AtCartHigh}) | sel_colour | sel_slot_ram;
    unique case (at)
      AtRam:      own_addr = {5'd0, addr};
      AtRom:      own_addr = {5'd1, addr};
      AtCartLow:  own_addr = {1'b1, bank_q, addr[12:0]};
      AtCartHigh: own_addr = {2'b11, bank_q[5:0], addr[12:0]};
      default:    own_addr = {5'd2, addr};
    endcase
    // The port has RAM under it. Writing there also writes the RAM, as in the original.
    if (at == AtPort && we) own_needed = 1'b1;
    if (at == AtPort) own_addr = {5'd0, addr};
  end

  // The cartridge's registers
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      bank_q  <= '0;
      exrom_q <= 1'b0;
      game_q  <= 1'b0;
    end else if (!started_q) begin
      bank_q  <= '0;
      exrom_q <= (cart inside {CartPlain, CartOcean, CartFunPlay, CartMagicDesk}) & cart_i[3];
      game_q  <= (cart == CartEasyFlash) | ((cart inside {CartPlain, CartOcean}) & cart_i[4]);
    end else if (reg_act && we && sel_slot && !addr[8]) begin
      unique case (cart)
        CartOcean: bank_q <= {1'b0, wdata[5:0]} & cart_i[14:8];
        CartFunPlay: begin
          bank_q  <= {3'd0, wdata[0], wdata[5:3]} & cart_i[14:8];
          exrom_q <= (wdata != 8'h86);
        end
        CartMagicDesk: begin
          bank_q  <= wdata[6:0] & cart_i[14:8];
          exrom_q <= ~wdata[7];
        end
        CartEasyFlash: begin
          if (addr[7:0] == 8'h00) bank_q <= {1'b0, wdata[5:0]} & cart_i[14:8];
          if (addr[7:0] == 8'h02) begin
            exrom_q <= wdata[1];
            game_q  <= wdata[0] | ~wdata[2];
          end
        end
        default: ;
      endcase
    end
  end

  ///////////
  // Chips //
  ///////////

  logic        tick;
  logic        vic_ready, vic_idle, ba, vic_irq, vic_valid, vic_colour;
  logic [13:0] vic_addr;
  logic [7:0]  vic_rdata, sid_rdata, cia1_rdata, cia2_rdata;
  logic        sid_idle, cia1_irq, cia2_irq, mains_q;
  logic [3:0]  pix_colour;
  logic [7:0]  pa, pb, pa_in, pb_in, bank_pins, unused_pb;

  c64_vic u_vic (
    .clk_i,
    .rst_ni,
    .tick_i      (tick),
    .ready_o     (vic_ready),
    .idle_o      (vic_idle),
    .ba_o        (ba),
    .irq_o       (vic_irq),
    .reg_we_i    (reg_act & we & sel_vic),
    .reg_re_i    (reg_act & ~we & sel_vic),
    .reg_addr_i  (addr[5:0]),
    .reg_wdata_i (wdata),
    .reg_rdata_o (vic_rdata),
    .mem_valid_o (vic_valid),
    .mem_colour_o(vic_colour),
    .mem_addr_o  (vic_addr),
    .mem_ready_i (mem_ready_i),
    .mem_rdata_i,
    .pix_valid_o,
    .pix_y_o,
    .pix_x_o,
    .pix_colour_o(pix_colour),
    .pix_ready_i,
    .frame_o
  );

  c64_sid u_sid (
    .clk_i,
    .rst_ni,
    .tick_i     (tick),
    .idle_o     (sid_idle),
    .reg_we_i   (reg_act & we & sel_sid),
    .reg_addr_i (addr[4:0]),
    .reg_wdata_i(wdata),
    .reg_rdata_o(sid_rdata),
    .audio_o
  );

  // Keys connect a column with a row, and both pull each other down. The joysticks pull at the same pins.
  always_comb begin
    pa_in = ~{3'd0, joy2_i};
    pb_in = ~{3'd0, joy1_i};
    for (int unsigned i = 0; i < 8; i++) begin
      if (!pa[i]) pb_in = pb_in & ~keys_i[8*i+:8];
      if ((keys_i[8*i+:8] & ~pb) != '0) pa_in[i] = 1'b0;
    end
  end

  c64_cia u_cia1 (
    .clk_i,
    .rst_ni,
    .tick_i     (tick),
    .mains_i    (mains_q),
    .flag_i     (1'b0),
    .reg_we_i   (reg_act & we & sel_cia1),
    .reg_re_i   (reg_act & ~we & sel_cia1),
    .reg_addr_i (addr[3:0]),
    .reg_wdata_i(wdata),
    .reg_rdata_o(cia1_rdata),
    .pa_i       (pa_in),
    .pa_o       (pa),
    .pb_i       (pb_in),
    .pb_o       (pb),
    .irq_o      (cia1_irq)
  );

  c64_cia u_cia2 (
    .clk_i,
    .rst_ni,
    .tick_i     (tick),
    .mains_i    (mains_q),
    .flag_i     (1'b0),
    .reg_we_i   (reg_act & we & sel_cia2),
    .reg_re_i   (reg_act & ~we & sel_cia2),
    .reg_addr_i (addr[3:0]),
    .reg_wdata_i(wdata),
    .reg_rdata_o(cia2_rdata),
    .pa_i       (8'hFF),
    .pa_o       (bank_pins),
    .pb_i       (8'hFF),
    .pb_o       (unused_pb),
    .irq_o      (cia2_irq)
  );

  assign irq = vic_irq | cia1_irq;
  assign nmi = cia2_irq | restore_i;

  // The palette "Pepto", with 4 bits for each of red, green and blue
  always_comb begin
    unique case (pix_colour)
      4'd0:    pix_rgb_o = 12'h000;
      4'd1:    pix_rgb_o = 12'hFFF;
      4'd2:    pix_rgb_o = 12'h633;
      4'd3:    pix_rgb_o = 12'h7AA;
      4'd4:    pix_rgb_o = 12'h748;
      4'd5:    pix_rgb_o = 12'h584;
      4'd6:    pix_rgb_o = 12'h327;
      4'd7:    pix_rgb_o = 12'hBC7;
      4'd8:    pix_rgb_o = 12'h752;
      4'd9:    pix_rgb_o = 12'h430;
      4'd10:   pix_rgb_o = 12'h965;
      4'd11:   pix_rgb_o = 12'h444;
      4'd12:   pix_rgb_o = 12'h666;
      4'd13:   pix_rgb_o = 12'h9D8;
      4'd14:   pix_rgb_o = 12'h66B;
      default: pix_rgb_o = 12'h999;
    endcase
  end

  ////////////
  // Memory //
  ////////////

  logic [1:0]  video_bank;
  logic [20:0] video_addr;
  logic        own_valid, own_ready;

  assign video_bank = ~bank_pins[1:0];

  always_comb begin
    video_addr = {5'd0, video_bank, vic_addr};
    // The video chip sees the characters in two of its four banks.
    if (!video_bank[0] && vic_addr[13:12] == 2'b01) video_addr = {9'h01D, vic_addr[11:0]};
    if (vic_colour) video_addr = {11'h0B6, vic_addr[9:0]};
  end

  assign own_valid   = (state_q == StAct) & own_needed;
  assign own_ready   = own_valid & mem_ready_i;
  assign mem_valid_o = vic_valid | own_valid;
  assign mem_we_o    = own_valid & we;
  assign mem_addr_o  = own_valid ? own_addr : video_addr;
  assign mem_wdata_o = wdata;

  //////////////
  // Sequence //
  //////////////

  localparam int unsigned Mains = 19705;     // cycles for 1/50 s

  logic        go, chips_idle, act_done;
  logic [14:0] mains_count_q;

  assign chips_idle   = vic_idle & sid_idle;
  assign tick         = (state_q == StStart) & go;
  assign act_done     = own_needed ? own_ready : chips_idle;
  assign reg_act      = (state_q == StAct) & act_done;
  assign ce           = (state_q == StCpu) & chips_idle;
  assign host_ready_o = (state_q == StHost);
  assign host_rdata_o = rdata_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= StStart;
      started_q     <= 1'b0;
      host_q        <= 1'b0;
      rdata_q       <= '0;
      ddr_q         <= '0;
      port_q        <= '0;
      mains_count_q <= '0;
      mains_q       <= 1'b0;
    end else begin
      started_q <= 1'b1;
      mains_q   <= 1'b0;
      if (tick) begin
        mains_count_q <= mains_count_q + 15'd1;
        if (mains_count_q == 15'(Mains - 1)) begin
          mains_count_q <= '0;
          mains_q       <= 1'b1;
        end
      end

      unique case (state_q)
        StStart: begin
          if (hold_i && host_valid_i && chips_idle) begin
            host_q  <= 1'b1;
            state_q <= StAct;
          end else if (go) begin
            state_q <= StVideo;
          end
        end
        StVideo: begin
          if (vic_ready) begin
            // The CPU waits for the video chip only when it wants to read.
            if (ba || cpu_we) state_q <= StAct;
            else if (chips_idle) state_q <= StStart;
          end
        end
        StAct: begin
          if (act_done) begin
            state_q <= host_q ? StHost : StCpu;
            rdata_q <= 8'hFF;
            if (own_needed) rdata_q <= sel_colour ? {4'd0, mem_rdata_i[3:0]} : mem_rdata_i;
            if (sel_vic) rdata_q <= vic_rdata;
            if (sel_sid) rdata_q <= sid_rdata;
            if (sel_cia1) rdata_q <= cia1_rdata;
            if (sel_cia2) rdata_q <= cia2_rdata;
            if (at == AtPort) begin
              rdata_q <= addr[0] ? pins : ddr_q;
              if (we && addr[0]) port_q <= wdata;
              if (we && !addr[0]) ddr_q <= wdata;
            end
          end
        end
        StCpu: if (chips_idle) state_q <= StStart;
        StHost: begin
          host_q  <= 1'b0;
          state_q <= StStart;
        end
        default: state_q <= StStart;
      endcase
    end
  end

  ///////////
  // Speed //
  ///////////

  // 25 MHz are 4542 / 179 of the original's 985,248 Hz. The budget may go up to 10 ms, to catch up.
  localparam int unsigned        Gain      = 179;
  localparam int unsigned        Cost      = 4542;
  localparam logic signed [26:0] MaxBudget = 27'sd44_750_000;

  logic signed [26:0] budget_q, budget_next;

  assign go          = ~hold_i & started_q & (unlimited_i | (budget_q >= 0));
  assign idle_o      = hold_i & (state_q == StStart) & chips_idle & ~host_valid_i;
  assign budget_next = budget_q + 27'(Gain) - (tick ? 27'(Cost) : 27'd0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      budget_q <= '0;
      time_o   <= '0;
      late_o   <= 1'b0;
    end else begin
      if (tick) time_o <= time_o + 32'd1;
      late_o <= ~hold_i & ~unlimited_i & (budget_q >= MaxBudget);
      if (hold_i || unlimited_i) budget_q <= '0;
      else if (budget_q >= MaxBudget) budget_q <= budget_q - (tick ? 27'(Cost) : 27'd0);
      else budget_q <= budget_next;
    end
  end

  logic unused;
  assign unused = ^{cpu_sync, unused_pb, bank_pins[7:2], cart_i[15], cart_i[7:5]};

endmodule
