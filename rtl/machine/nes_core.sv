// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The NES (NTSC) without its memory: the CPU, picture and sound units, the map of the memory, the cartridge's board,
// and the order in which they act. See docs/spec/machines.md.
//
// In each cycle of the CPU, first the picture unit runs for three pixels, then the CPU does its access. So one part at a
// time uses the memory, and how long that takes makes no difference to the machine.
//
// Memory, 2 MB:
//   0x000800  RAM, 2 KB
//   0x002000  RAM for the tables of tiles, 2 KB, and 2 KB more for cartridges with four tables
//   0x004000  pattern RAM, 8 KB
//   0x006000  RAM of the cartridge, 8 KB
//   0x100000  program, up to 512 KB
//   0x180000  patterns, up to 512 KB
//
// cart_i: see nes_cart

module nes_core (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        unlimited_i,    // run as fast as possible
  input  logic        hold_i,         // the machine stands still
  output logic        idle_o,         // it does so now, and nothing uses the memory
  input  logic [15:0] cart_i,
  // Controllers: right, left, down, up, start, select, B, A
  input  logic [7:0]  pad1_i,
  input  logic [7:0]  pad2_i,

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
  output logic [8:0]  pix_x_o,        // 32 to 287
  output logic [11:0] pix_rgb_o,
  input  logic        pix_ready_i,
  output logic        frame_o,

  output logic [14:0] audio_o,        // 0 to 30000

  output logic [31:0] time_o,         // cycles since the reset
  output logic        late_o          // the memory was too slow, and time was lost
);

  // StPicture waits for the picture unit, StAct is the access, and StCpu gives the CPU its cycle.
  typedef enum logic [2:0] {StStart, StPicture, StAct, StCpu, StHost} state_e;

  // Who has the cycle. During a DMA, the CPU stands still.
  typedef enum logic [2:0] {ByCpu, ByHost, ByAlign, ByRead, ByWrite, ByWait, BySample} by_e;

  state_e state_q;
  by_e    by_q, by;
  logic   started_q, tick, go;

  logic        ce, cpu_we, cpu_sync, irq, nmi;
  logic [15:0] cpu_addr;
  logic [7:0]  cpu_wdata, rdata_q;

  cpu_65xx #(
    .Cmos(1'b0),
    .Bcd (1'b0)
  ) u_cpu (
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

  /////////
  // DMA //
  /////////

  // Writing a page to 0x4014 copies it to the sprites, and the sound unit fetches its samples. Both start when the CPU
  // wants to read.
  logic        sprites_wait_q, sample_wait_q;
  logic [7:0]  page_q, place_q, dma_data_q;
  logic [1:0]  wait_q;
  logic        dmc_wants, steal;
  logic [15:0] dmc_addr;

  assign steal = (by_q == ByCpu) & ~cpu_we & (sprites_wait_q | sample_wait_q);

  /////////
  // Map //
  /////////

  logic [15:0] addr;
  logic        we, act, act_done, reg_act;
  logic [7:0]  wdata, bus_q, rdata;

  always_comb begin
    unique case (by_q)
      ByHost:   {we, addr, wdata} = {host_we_i, host_addr_i, host_wdata_i};
      ByRead:   {we, addr, wdata} = {1'b0, page_q, place_q, cpu_wdata};
      BySample: {we, addr, wdata} = {1'b0, dmc_addr, cpu_wdata};
      default:  {we, addr, wdata} = {cpu_we, cpu_addr, cpu_wdata};
    endcase
    if (by_q == ByWrite) wdata = dma_data_q;
  end

  logic sel_ram, sel_video, sel_io, sel_cart, sel_status, sel_pads;
  assign act        = (by_q != ByWrite);
  assign sel_ram    = act & (addr[15:13] == 3'd0);
  assign sel_video  = act & (addr[15:13] == 3'd1);
  assign sel_io     = act & (addr[15:5] == 11'h200) & (addr[4:3] != 2'b11);
  assign sel_cart   = act & ((addr[15:13] == 3'd3) | addr[15]);
  assign sel_status = sel_io & (addr[4:0] == 5'h15);
  assign sel_pads   = sel_io & (addr[4:1] == 4'hB);

  ///////////
  // Parts //
  ///////////

  logic        picture_ready, picture_idle, video_valid, vram_palette, watched, watch, watch_read;
  logic [13:0] video_addr, vram_addr, watch_addr, cart_video_addr;
  logic [23:0] watch_time;
  logic [7:0]  video_rdata, status;
  logic        sound_idle, sound_irq, cart_irq, cart_open, cart_writable, video_writable;
  logic [20:0] cart_addr, cart_video_mem;

  nes_ppu u_ppu (
    .clk_i,
    .rst_ni,
    .tick_i        (tick),
    .ready_o       (picture_ready),
    .idle_o        (picture_idle),
    .nmi_o         (nmi),
    .reg_we_i      (reg_act & sel_video & we),
    .reg_re_i      (reg_act & sel_video & ~we),
    .reg_addr_i    (addr[2:0]),
    .reg_wdata_i   (wdata),
    .reg_rdata_o   (video_rdata),
    .dma_we_i      (reg_act & (by_q == ByWrite)),
    .vram_addr_o   (vram_addr),
    .vram_palette_o(vram_palette),
    .vram_rdata_i  (mem_rdata_i),
    .mem_valid_o   (video_valid),
    .mem_addr_o    (video_addr),
    .mem_ready_i,
    .mem_rdata_i,
    .watched_i     (watched),
    .watch_o       (watch),
    .watch_read_o  (watch_read),
    .watch_addr_o  (watch_addr),
    .watch_time_o  (watch_time),
    .pix_valid_o,
    .pix_y_o,
    .pix_x_o,
    .pix_rgb_o,
    .pix_ready_i,
    .frame_o
  );

  nes_apu u_apu (
    .clk_i,
    .rst_ni,
    .tick_i     (tick),
    .idle_o     (sound_idle),
    .irq_o      (sound_irq),
    .reg_we_i   (reg_act & sel_io & we & (addr[4:0] != 5'h14) & (addr[4:0] != 5'h16)),
    .reg_addr_i (addr[4:0]),
    .reg_wdata_i(wdata),
    .status_re_i(reg_act & sel_status & ~we),
    .status_o   (status),
    .dmc_wants_o(dmc_wants),
    .dmc_addr_o (dmc_addr),
    .dmc_fill_i (reg_act & (by_q == BySample)),
    .dmc_data_i (rdata),
    .audio_o
  );

  // When the CPU reads the palette, the buffer of the picture unit gets what is behind it.
  always_comb begin
    cart_video_addr = vram_addr;
    if (vram_palette) cart_video_addr[12] = 1'b0;
    if (video_valid) cart_video_addr = video_addr;
  end

  nes_cart u_cart (
    .clk_i,
    .rst_ni,
    .cfg_i           (cart_i),
    .tick_i          (tick),
    .irq_o           (cart_irq),
    .addr_i          (addr),
    .we_i            (reg_act & sel_cart & we),
    .wdata_i         (wdata),
    .open_o          (cart_open),
    .writable_o      (cart_writable),
    .mem_addr_o      (cart_addr),
    .video_addr_i    (cart_video_addr),
    .video_writable_o(video_writable),
    .video_mem_addr_o(cart_video_mem),
    .watch_i         (watch),
    .watch_read_i    (watch_read),
    .watch_addr_i    (watch_addr),
    .watch_time_i    (watch_time),
    .watches_o       (watched)
  );

  assign irq = sound_irq | cart_irq;

  // Controllers, one button at a time
  logic [1:0][7:0] pads, pads_q;
  logic            strobe_q, pad_bit;
  assign pads    = {pad2_i, pad1_i};
  assign pad_bit = strobe_q ? pads[addr[0]][0] : pads_q[addr[0]][0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pads_q   <= '0;
      strobe_q <= 1'b0;
    end else if (reg_act && sel_pads) begin
      if (we && !addr[0]) begin
        strobe_q <= wdata[0];
        if (wdata[0]) pads_q <= pads;
      end
      for (int unsigned i = 0; i < 2; i++) begin
        if (!we && !strobe_q && addr[0] == 1'(i)) pads_q[i] <= {1'b1, pads_q[i][7:1]};
      end
    end
  end

  ////////////
  // Memory //
  ////////////

  logic own_needed, own_valid;

  always_comb begin
    own_needed = sel_ram;
    if (sel_cart) own_needed = we ? cart_writable : ~cart_open;
    if (sel_video && addr[2:0] == 3'd7) own_needed = ~we | (~vram_palette & video_writable);

    mem_addr_o = cart_video_mem;
    if (own_valid && sel_ram) mem_addr_o = {10'd1, addr[10:0]};
    if (own_valid && sel_cart) mem_addr_o = cart_addr;
  end

  // The registers of the picture unit wait until it has drawn what came before.
  logic parts_idle;
  assign parts_idle  = (picture_idle | ~(sel_video | (by_q == ByWrite))) &
                       (sound_idle | ~(sel_io | (by_q == BySample)));
  assign own_valid   = (state_q == StAct) & own_needed & parts_idle;
  assign mem_valid_o = video_valid | own_valid;
  assign mem_we_o    = own_valid & we;
  assign mem_wdata_o = wdata;

  assign act_done = own_needed ? (own_valid & mem_ready_i) : parts_idle;
  assign reg_act  = (state_q == StAct) & act_done;

  always_comb begin
    rdata = bus_q;
    if (own_needed) rdata = mem_rdata_i;
    if (sel_video) rdata = video_rdata;
    if (sel_status) rdata = status | {2'd0, bus_q[5], 5'd0};
    if (sel_pads) rdata = {bus_q[7:5], 4'd0, pad_bit};
  end

  //////////////
  // Sequence //
  //////////////

  // The interrupts are settled when the sound unit is done, and the picture unit has moved its address.
  logic settled;
  assign settled      = picture_ready & (picture_idle | ~sel_video) & sound_idle;
  assign ce           = (state_q == StCpu) & settled;
  assign tick         = go & (ce | ((state_q == StStart) & sound_idle & picture_ready));
  assign host_ready_o = (state_q == StHost);
  assign host_rdata_o = rdata_q;

  always_comb begin
    by = by_q;
    if (steal) begin
      if (sprites_wait_q) by = time_o[0] ? ByAlign : ByRead;
      else by = ByWait;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q        <= StStart;
      by_q           <= ByCpu;
      started_q      <= 1'b0;
      sprites_wait_q <= 1'b0;
      sample_wait_q  <= 1'b0;
      page_q         <= '0;
      place_q        <= '0;
      dma_data_q     <= '0;
      wait_q         <= '0;
      rdata_q        <= '0;
      bus_q          <= '0;
    end else begin
      started_q <= 1'b1;
      if (tick) sample_wait_q <= dmc_wants;

      unique case (state_q)
        StStart: begin
          if (hold_i && host_valid_i && by_q == ByCpu && picture_idle && sound_idle) begin
            by_q    <= ByHost;
            state_q <= StAct;
          end else if (tick) begin
            state_q <= StPicture;
          end
        end
        StPicture: begin
          if (picture_ready) begin
            state_q <= StAct;
            by_q    <= by;
            wait_q  <= 2'd2;
            if (steal) begin
              // The first cycle of a DMA does nothing.
              state_q <= StStart;
              if (sprites_wait_q) sprites_wait_q <= 1'b0;
            end
            if (by_q == ByAlign) by_q <= ByRead;
            if (by_q == ByWait) begin
              wait_q <= wait_q - 2'd1;
              if (wait_q == 2'd1) by_q <= BySample;
            end
            if (by_q inside {ByAlign, ByWait}) state_q <= StStart;
          end
        end
        StAct: begin
          if (act_done) begin
            rdata_q <= rdata;
            if (by_q != BySample && by_q != ByWrite) bus_q <= we ? wdata : rdata;
            unique case (by_q)
              ByHost: state_q <= StHost;
              ByRead: begin
                dma_data_q <= rdata;
                by_q       <= ByWrite;
                state_q    <= StStart;
              end
              ByWrite: begin
                place_q <= place_q + 8'd1;
                by_q    <= (place_q == '1) ? ByCpu : ByRead;
                state_q <= StStart;
              end
              BySample: begin
                by_q    <= ByCpu;
                state_q <= StStart;
              end
              default: state_q <= StCpu;
            endcase
            if (sel_io && we && addr[4:0] == 5'h14) begin
              sprites_wait_q <= 1'b1;
              page_q         <= wdata;
            end
          end
        end
        StCpu: if (ce) state_q <= tick ? StPicture : StStart;
        StHost: begin
          by_q    <= ByCpu;
          state_q <= StStart;
        end
        default: state_q <= StStart;
      endcase
    end
  end

  ///////////
  // Speed //
  ///////////

  // 25 MHz are 880 / 63 of the original's 1,789,773 Hz. The budget may go up to 10 ms, to catch up.
  localparam int unsigned        Gain      = 63;
  localparam int unsigned        Cost      = 880;
  localparam logic signed [24:0] MaxBudget = 25'sd15_750_000;

  logic signed [24:0] budget_q;

  assign go     = (~hold_i | (by_q != ByCpu)) & started_q & (unlimited_i | (budget_q >= 0));
  assign idle_o = hold_i & (state_q == StStart) & (by_q == ByCpu) & picture_idle & sound_idle &
                  ~host_valid_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      budget_q <= '0;
      time_o   <= '0;
      late_o   <= 1'b0;
    end else begin
      if (tick) time_o <= time_o + 32'd1;
      late_o <= ~hold_i & ~unlimited_i & (budget_q >= MaxBudget);
      if (hold_i || unlimited_i) budget_q <= '0;
      else if (budget_q >= MaxBudget) budget_q <= budget_q - (tick ? 25'(Cost) : 25'd0);
      else budget_q <= budget_q + 25'(Gain) - (tick ? 25'(Cost) : 25'd0);
    end
  end

  logic unused;
  assign unused = cpu_sync;

endmodule
