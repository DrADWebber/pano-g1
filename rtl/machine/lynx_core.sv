// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The Atari Lynx without its memory: the CPU, Mikey, Suzy, the cartridge's address logic and the order in
// which they act. See docs/spec/machines.md.
//
// Each CPU cycle first lets its time pass, with everything that is due in it, and then does its access. So one
// part at a time uses the memory, and how long that takes makes no difference to the machine.
//
// Memory, 2 MB:
//   0x000000  RAM, 64 KB
//   0x01FE00  boot ROM and vectors, 512 bytes
//   0x100000  cartridge bank 0, up to 512 KB. Bytes that are not there must be 0xFF
//   0x180000  cartridge bank 1

module lynx_core #(
  parameter int unsigned TicksPer25 = 16     // MHz of the original, while our clock has 25 MHz
) (
  input  logic               clk_i,
  input  logic               rst_ni,

  input  logic               unlimited_i,    // run as fast as possible
  input  logic               hold_i,         // the CPU stands still, and time with it
  output logic               idle_o,         // it does so now, and nothing uses the memory
  input  logic [1:0][3:0]    page_bits_i,    // of each cartridge bank: 8 to 11, or 0 for none
  input  logic [7:0]         joystick_i,
  input  logic [7:0]         switches_i,

  // Accesses as the CPU would make them, while it stands still. Hold until ready.
  input  logic               host_valid_i,
  input  logic               host_we_i,
  input  logic [15:0]        host_addr_i,
  input  logic [7:0]         host_wdata_i,
  output logic               host_ready_o,
  output logic [7:0]         host_rdata_o,

  // Hold until ready, with the data in the same clock.
  output logic               mem_valid_o,
  output logic               mem_we_o,
  output logic [20:0]        mem_addr_o,
  output logic [7:0]         mem_wdata_o,
  input  logic               mem_ready_i,
  input  logic [7:0]         mem_rdata_i,

  output logic               pix_valid_o,
  output logic [6:0]         pix_y_o,
  output logic [7:0]         pix_x_o,
  output logic [11:0]        pix_rgb_o,
  input  logic               pix_ready_i,
  output logic               frame_o,

  output logic [3:0]         passed_o,       // ticks that pass in this clock, with this sound
  output logic signed [10:0] audio_l_o,
  output logic signed [10:0] audio_r_o,

  output logic [31:0]        time_o,         // ticks since the reset
  output logic               late_o          // the memory was too slow, and time was lost
);

  typedef enum logic [2:0] {StStart, StTime, StAct, StPaint, StPaintTime, StCpu, StHost} state_e;

  state_e state_q;

  logic        ce, cpu_we, cpu_sync, irq;
  logic [15:0] cpu_addr;
  logic [7:0]  cpu_wdata, rdata_q;

  cpu_65xx #(.Cmos(1'b1)) u_cpu (
    .clk_i,
    .rst_ni,
    .ce_i    (ce),
    .rdy_i   (1'b1),
    .irq_i   (irq),
    .nmi_i   (1'b0),
    .addr_o  (cpu_addr),
    .we_o    (cpu_we),
    .wdata_o (cpu_wdata),
    .rdata_i (rdata_q),
    .sync_o  (cpu_sync)
  );

  ////////////////////
  // Address decode //
  ////////////////////

  logic        host_q;                       // the access is the host's
  logic [15:0] addr;
  logic        we;
  logic [7:0]  wdata;
  logic [7:0]  mapctl_q;

  assign addr  = host_q ? host_addr_i : cpu_addr;
  assign we    = host_q ? host_we_i : cpu_we;
  assign wdata = host_q ? host_wdata_i : cpu_wdata;

  logic sel_suzy, sel_mikey, sel_rom, sel_map, sel_cart, sel_ram, cart_bank;
  assign sel_suzy  = (addr[15:8] == 8'hFC) & ~mapctl_q[0] & ~sel_cart;
  assign sel_cart  = (addr[15:1] == 15'h7E59) & ~mapctl_q[0];          // 0xFCB2 and 0xFCB3
  assign sel_mikey = (addr[15:8] == 8'hFD) & ~mapctl_q[1];
  assign sel_map   = (addr == 16'hFFF9);
  assign sel_rom   = ((addr >= 16'hFE00) & (addr <= 16'hFFF7) & ~mapctl_q[2]) |
                     ((addr >= 16'hFFFA) & ~mapctl_q[3]);
  assign sel_ram   = ~(sel_suzy | sel_cart | sel_mikey | sel_map | sel_rom);
  assign cart_bank = addr[0];

  // The cartridge gets its page from a shift register and counts the bytes of the page itself.
  logic [7:0]  shifter_q;
  logic [10:0] counter_q, counter_mask;
  logic        strobe_q, cart_data_q;
  logic [3:0]  page_bits;
  logic [18:0] cart_addr;

  assign page_bits    = page_bits_i[cart_bank];
  assign counter_mask = {page_bits == 4'd11, page_bits >= 4'd10, page_bits >= 4'd9, 8'hFF};

  always_comb begin
    unique case (page_bits)
      4'd8:    cart_addr = {3'd0, shifter_q, 8'd0};
      4'd9:    cart_addr = {2'd0, shifter_q, 9'd0};
      4'd10:   cart_addr = {1'd0, shifter_q, 10'd0};
      default: cart_addr = {shifter_q, 11'd0};
    endcase
    cart_addr = cart_addr | 19'(counter_q & counter_mask);
  end

  //////////////////////
  // Chips and memory //
  //////////////////////

  logic        adv_valid, mikey_busy, suzy_busy, suzy_start, reg_act;
  logic [23:0] adv_ticks, paint_ticks;
  logic [2:0]  stolen;
  logic [7:0]  mikey_rdata, suzy_rdata;
  logic        mikey_mem_valid, mikey_mem_ready, suzy_mem_valid, suzy_mem_we, suzy_mem_ready;
  logic [15:0] mikey_mem_addr, suzy_mem_addr;
  logic [7:0]  suzy_mem_wdata;

  lynx_mikey u_mikey (
    .clk_i,
    .rst_ni,
    .adv_valid_i (adv_valid),
    .adv_ticks_i (adv_ticks),
    .busy_o      (mikey_busy),
    .stolen_o    (stolen),
    .reg_we_i    (reg_act & we & sel_mikey),
    .reg_addr_i  (addr[7:0]),
    .reg_wdata_i (wdata),
    .reg_rdata_o (mikey_rdata),
    .irq_o       (irq),
    .mem_valid_o (mikey_mem_valid),
    .mem_addr_o  (mikey_mem_addr),
    .mem_ready_i (mikey_mem_ready),
    .mem_rdata_i,
    .pix_valid_o,
    .pix_y_o,
    .pix_x_o,
    .pix_rgb_o,
    .pix_ready_i,
    .frame_o,
    .passed_o,
    .audio_l_o,
    .audio_r_o
  );

  lynx_suzy u_suzy (
    .clk_i,
    .rst_ni,
    .reg_we_i    (reg_act & we & sel_suzy),
    .reg_addr_i  (addr[7:0]),
    .reg_wdata_i (wdata),
    .reg_rdata_o (suzy_rdata),
    .joystick_i,
    .switches_i,
    .start_i     (suzy_start),
    .busy_o      (suzy_busy),
    .ticks_o     (paint_ticks),
    .mem_valid_o (suzy_mem_valid),
    .mem_we_o    (suzy_mem_we),
    .mem_addr_o  (suzy_mem_addr),
    .mem_wdata_o (suzy_mem_wdata),
    .mem_ready_i (suzy_mem_ready),
    .mem_rdata_i
  );

  // The CPU reads its RAM while its time passes. Nothing that happens meanwhile changes the RAM. The two may
  // want the memory at once, so whoever was first keeps it until the end of the access.
  logic own_valid, own_got_q, own_needed, own_early;
  logic lock_q, lock_mikey_q, grant_mikey;

  assign own_needed  = sel_ram | sel_rom | (sel_cart & ~we & (page_bits != '0));
  assign own_early   = (state_q == StTime) & ~we & (sel_ram | sel_rom);
  assign own_valid   = own_needed & ~own_got_q & ~(we & sel_rom) & (own_early | (state_q == StAct));
  assign grant_mikey = lock_q ? lock_mikey_q : mikey_mem_valid;

  always_comb begin
    mem_we_o    = 1'b0;
    mem_wdata_o = suzy_mem_wdata;
    if (state_q == StPaint) begin
      mem_valid_o = suzy_mem_valid;
      mem_we_o    = suzy_mem_we;
      mem_addr_o  = {5'd0, suzy_mem_addr};
    end else if (grant_mikey) begin
      mem_valid_o = mikey_mem_valid;
      mem_addr_o  = {5'd0, mikey_mem_addr};
    end else begin
      mem_valid_o = own_valid;
      mem_we_o    = we;
      mem_wdata_o = wdata;
      mem_addr_o  = sel_cart ? {1'b1, cart_bank, cart_addr} : {4'd0, sel_rom, addr};
    end
  end

  assign suzy_mem_ready  = mem_ready_i & (state_q == StPaint);
  assign mikey_mem_ready = mem_ready_i & (state_q != StPaint) & grant_mikey;

  logic own_ready;
  assign own_ready = mem_ready_i & own_valid & ~grant_mikey & (state_q != StPaint);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      lock_q       <= 1'b0;
      lock_mikey_q <= 1'b0;
    end else begin
      lock_q       <= mem_valid_o & ~mem_ready_i;
      lock_mikey_q <= grant_mikey;
    end
  end

  //////////////
  // Sequence //
  //////////////

  logic [15:0] last_addr_q;
  logic        sequential, act_done, go;
  logic        started_q;

  assign sequential = (cpu_addr == last_addr_q + 16'd1) & (cpu_addr[7:0] != '0);
  assign adv_valid  = ((state_q == StStart) & go) | ((state_q == StPaint) & started_q & ~suzy_busy);
  assign adv_ticks  = (state_q == StPaint) ? paint_ticks : (sequential ? 24'd4 : 24'd5);
  assign act_done   = ~own_needed | own_got_q | own_ready | (we & sel_rom);
  assign reg_act    = (state_q == StAct) & act_done;
  assign ce         = (state_q == StCpu) & ~suzy_busy & ~mikey_busy;
  assign suzy_start = (state_q == StPaint) & ~started_q;
  assign host_ready_o = (state_q == StHost) & ~suzy_busy & ~mikey_busy;
  assign host_rdata_o = rdata_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= StStart;
      host_q      <= 1'b0;
      own_got_q   <= 1'b0;
      started_q   <= 1'b0;
      rdata_q     <= '0;
      last_addr_q <= '0;
      mapctl_q    <= '0;
      shifter_q   <= '0;
      counter_q   <= '0;
      strobe_q    <= 1'b0;
      cart_data_q <= 1'b0;
    end else begin
      if (own_ready) begin
        own_got_q <= 1'b1;
        rdata_q   <= mem_rdata_i;
      end

      unique case (state_q)
        StStart: begin
          own_got_q <= 1'b0;
          started_q <= 1'b0;
          if (hold_i && host_valid_i && !mikey_busy) begin
            host_q  <= 1'b1;
            state_q <= StAct;
          end else if (go) begin
            last_addr_q <= cpu_addr;
            state_q     <= StTime;
          end
        end
        StTime: if (!mikey_busy) state_q <= StAct;

        StAct: begin
          if (act_done) begin
            state_q <= host_q ? StHost : StCpu;
            if (sel_suzy) rdata_q <= suzy_rdata;
            if (sel_mikey) rdata_q <= mikey_rdata;
            if (sel_map) rdata_q <= mapctl_q;
            if (sel_cart && page_bits == '0) rdata_q <= 8'hFF;
            if (sel_cart && !strobe_q) counter_q <= counter_q + 11'd1;
            if (we && sel_map) mapctl_q <= wdata;
            if (we && sel_mikey) begin
              unique case (addr[7:0])
                8'h87: begin
                  strobe_q <= wdata[0];
                  if (wdata[0]) counter_q <= '0;
                  if (wdata[0] && !strobe_q) shifter_q <= {shifter_q[6:0], cart_data_q};
                end
                8'h8B: cart_data_q <= wdata[1];
                8'h91: if (!host_q) state_q <= StPaint;
                default: ;
              endcase
            end
          end
        end

        // The CPU sleeps until all sprites are painted.
        StPaint: begin
          started_q <= 1'b1;
          if (started_q && !suzy_busy) state_q <= StPaintTime;
        end
        StPaintTime: if (!mikey_busy) state_q <= StCpu;

        StCpu: if (ce) state_q <= StStart;
        StHost: begin
          if (host_ready_o) begin
            host_q  <= 1'b0;
            state_q <= StStart;
          end
        end
        default: state_q <= StStart;
      endcase
    end
  end

  ///////////
  // Speed //
  ///////////

  // The budget is in 25ths of a tick. It may go below 0, and is paid back before the next CPU cycle.
  localparam logic signed [30:0] MaxBudget = 31'sd4_000_000;    // 10 ms

  logic signed [30:0] budget_q;
  logic [23:0]        spent;

  assign go    = ~hold_i & ~mikey_busy & (unlimited_i | (budget_q >= 0));
  assign idle_o = hold_i & (state_q == StStart) & ~mikey_busy & ~suzy_busy & ~host_valid_i;
  assign spent = adv_valid ? (adv_ticks + 24'(stolen)) : 24'd0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      budget_q <= '0;
      time_o   <= '0;
      late_o   <= 1'b0;
    end else begin
      time_o <= time_o + 32'(spent);
      late_o <= 1'b0;
      if (hold_i || unlimited_i) begin
        budget_q <= '0;
      end else if (budget_q >= MaxBudget) begin
        late_o   <= 1'b1;
        budget_q <= budget_q - 31'(spent) * 31'd25;
      end else begin
        budget_q <= budget_q + 31'(TicksPer25) - 31'(spent) * 31'd25;
      end
    end
  end

  logic unused;
  assign unused = ^{cpu_sync, page_bits_i};

endmodule
