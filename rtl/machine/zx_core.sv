// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The ZX Spectrum, 48K or 128K, without its memory: the CPU, picture, sound and tape, the map of the memory, and the
// order in which they act. See docs/spec/machines.md.
//
// The CPU does one operation at a time. First its T-states pass, one after the other, and in each of them the picture
// unit may read, and may make the CPU wait. After that, the CPU gets its byte. So one part at a time uses the memory,
// and how long that takes makes no difference to the machine.
//
// Memory, 2 MB:
//   0x020000  RAM, 8 banks of 16 KB. A 48K has banks 5, 2 and 0
//   0x100000  ROM 0 of a 128K, 16 KB
//   0x104000  ROM 1 of a 128K, or the ROM of a 48K
//   0x108000  what the CPU sees at 0x0000 to 0x00FF at first, if cart_i[1] is 1. It is gone when the CPU leaves it
//   0x140000  the tape; see zx_tape
//
// cart_i: 0 a 128K, 1 start with the memory at 0x108000

module zx_core (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        unlimited_i,    // run as fast as possible
  input  logic        hold_i,         // the machine stands still
  output logic        idle_o,         // it does so now, and nothing uses the memory
  input  logic [15:0] cart_i,
  input  logic [63:0] keys_i,         // 8 for each half of a row, of which 5 count
  input  logic [4:0]  joystick_i,     // Kempston: right, left, down, up, fire
  input  logic        play_i,         // the tape runs
  input  logic        rewind_i,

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

  output logic [14:0] audio_o,        // 0 to 20478

  output logic [31:0] time_o,         // T-states since the reset
  output logic        late_o          // the memory was too slow, and time was lost
);

  // StTime: the T-states of an operation. StSettle: the other parts finish. StAct: its access.
  typedef enum logic [1:0] {StTime, StSettle, StAct} state_e;

  state_e state_q;
  logic   go, step, stall, by_host_q, big;
  assign big = cart_i[0];

  /////////
  // CPU //
  /////////

  typedef enum logic [2:0] {OpFetch, OpRead, OpWrite, OpIn, OpOut, OpWork, OpInt} op_e;

  logic        cpu_first, cpu_valid, cpu_ready, irq;
  op_e         cpu_op;
  logic [2:0]  cpu_op_bits;
  logic [3:0]  cpu_len, passed_q;
  logic [15:0] cpu_addr, cpu_refresh;
  logic [7:0]  cpu_wdata, rdata;
  assign cpu_op = op_e'(cpu_op_bits);

  cpu_z80 u_cpu (
    .clk_i,
    .rst_ni,
    .sega_i   (1'b0),
    .start_i  (1'b1),
    .first_o  (cpu_first),
    .int_i    (irq),
    .nmi_i    (1'b0),
    .valid_o  (cpu_valid),
    .op_o     (cpu_op_bits),
    .len_o    (cpu_len),
    .addr_o   (cpu_addr),
    .refresh_o(cpu_refresh),
    .wdata_o  (cpu_wdata),
    .ready_i  (cpu_ready),
    .rdata_i  (rdata)
  );

  /////////
  // Map //
  /////////

  logic [15:0] addr;
  logic        we, mem_op, in_op, out_op, writable, boot_q, locked_q;
  logic [7:0]  wdata;
  logic [2:0]  bank_q, bank;           // at 0xC000
  logic        shadow_q, rom_q;        // the picture is in bank 7, and ROM 1
  logic [20:0] mem_addr;

  assign addr   = by_host_q ? host_addr_i : cpu_addr;
  assign wdata  = by_host_q ? host_wdata_i : cpu_wdata;
  assign we     = by_host_q ? host_we_i : (cpu_op inside {OpWrite, OpOut});
  assign mem_op = by_host_q | (cpu_op inside {OpFetch, OpRead, OpWrite});
  assign in_op  = ~by_host_q & (cpu_op == OpIn);
  assign out_op = ~by_host_q & (cpu_op == OpOut);

  always_comb begin
    unique case (addr[15:14])
      2'd1:    bank = 3'd5;
      2'd2:    bank = 3'd2;
      default: bank = bank_q;
    endcase
    writable = (addr[15:14] != 2'd0);
    mem_addr = {4'b0001, bank, addr[13:0]};
    if (!writable) begin
      mem_addr = {6'b10_0000, rom_q | ~big, addr[13:0]};
      if (boot_q && addr[13:8] == '0) mem_addr = {13'h1080, addr[7:0]};
    end
  end

  logic mem_act, mem_wants;
  assign mem_wants = mem_op & (~we | writable);
  assign mem_act   = (state_q == StAct) & mem_wants;

  // Banks 1, 3, 5 and 7 are also the picture unit's. When it reads, the CPU waits at the start of an access, and before
  // each T-state in which it only has such an address on the bus. A port of the picture unit counts as such memory from
  // its second T-state.
  logic shared, checked, ula_waits;
  assign shared = (cpu_addr[15:14] == 2'd1) | ((cpu_addr[15:14] == 2'd3) & big & bank_q[0]);

  always_comb begin
    unique case (cpu_op)
      OpFetch, OpRead, OpWrite: checked = shared & (passed_q == '0);
      OpIn, OpOut: begin
        checked = shared;
        if (!cpu_addr[0]) checked = (passed_q == 4'd1) | (shared & (passed_q == '0));
      end
      default: checked = shared;
    endcase
  end

  ///////////
  // Parts //
  ///////////

  logic        ula_idle, ula_valid, ay_idle, ay_tick, tape_idle, tape_valid, playing, ear;
  logic [12:0] ula_addr;
  logic [19:0] tape_addr;
  logic [7:0]  ula_bus, ay_rdata;
  logic [2:0]  border_q;
  logic [1:0]  speaker_q;
  logic        act_done, ay_port, page_port;

  zx_ula u_ula (
    .clk_i,
    .rst_ni,
    .big_i      (big),
    .step_i     (step),
    .idle_o     (ula_idle),
    .wait_o     (ula_waits),
    .irq_o      (irq),
    .bus_o      (ula_bus),
    .border_i   (border_q),
    .mem_valid_o(ula_valid),
    .mem_addr_o (ula_addr),
    .mem_ready_i(mem_ready_i),
    .mem_rdata_i,
    .pix_valid_o,
    .pix_y_o,
    .pix_x_o,
    .pix_rgb_o,
    .pix_ready_i,
    .frame_o
  );

  assign ay_port   = act_done & out_op & big & ~addr[1] & addr[15];
  assign page_port = act_done & out_op & big & ~addr[1] & ~addr[15];

  zx_ay u_ay (
    .clk_i,
    .rst_ni,
    .tick_i   (ay_tick),
    .idle_o   (ay_idle),
    .select_i (ay_port & addr[14]),
    .we_i     (ay_port & ~addr[14]),
    .wdata_i  (wdata),
    .rdata_o  (ay_rdata),
    .speaker_i(speaker_q),
    .audio_o
  );

  zx_tape u_tape (
    .clk_i,
    .rst_ni,
    .play_i,
    .rewind_i,
    .step_i     (step),
    .idle_o     (tape_idle),
    .playing_o  (playing),
    .ear_o      (ear),
    .mem_valid_o(tape_valid),
    .mem_addr_o (tape_addr),
    .mem_ready_i(mem_ready_i & ~ula_valid & ~mem_act),
    .mem_rdata_i
  );

  // Never two of them at once, except for the picture unit and the tape
  always_comb begin
    mem_valid_o = mem_act | ula_valid | tape_valid;
    mem_we_o    = mem_act & we;
    mem_wdata_o = wdata;
    mem_addr_o  = {1'b1, 20'h40000 + tape_addr};
    if (ula_valid) mem_addr_o = {4'b0001, 1'b1, shadow_q, 1'b1, 1'b0, ula_addr};
    if (mem_act) mem_addr_o = mem_addr;
  end

  // A key that is down is 0. The upper half of the address chooses the halves of rows, and several at once are possible.
  logic [4:0] keys;
  always_comb begin
    keys = '1;
    for (int unsigned i = 0; i < 8; i++) begin
      if (!addr[8+i]) keys &= ~keys_i[8*i+:5];
    end
  end

  always_comb begin
    rdata = 8'hFF;
    if (mem_op) begin
      rdata = mem_rdata_i;
    end else if (in_op) begin
      if (!addr[0]) rdata = {1'b1, playing ? ear : speaker_q[1], 1'b1, keys};
      else if (big && addr[15:14] == 2'b11 && !addr[1]) rdata = ay_rdata;
      else if (!addr[5]) rdata = {3'd0, joystick_i};
      else rdata = ula_bus;
    end
  end

  assign act_done = (state_q == StAct) & (mem_wants ? mem_ready_i : 1'b1);

  //////////////
  // Sequence //
  //////////////

  assign stall        = checked & ula_waits;
  assign step         = (state_q == StTime) & cpu_valid & go & ~hold_i & ula_idle & ay_idle &
                        tape_idle;
  assign ay_tick      = step & (time_o[3:0] == '1);
  assign cpu_ready    = act_done & ~by_host_q;
  assign host_ready_o = act_done & by_host_q;
  assign host_rdata_o = rdata;
  assign idle_o       = hold_i & (state_q == StTime) & ula_idle & ay_idle & tape_idle &
                        ~host_valid_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q   <= StTime;
      by_host_q <= 1'b0;
      passed_q  <= '0;
      boot_q    <= 1'b1;
      bank_q    <= '0;
      shadow_q  <= 1'b0;
      rom_q     <= 1'b0;
      locked_q  <= 1'b0;
      border_q  <= '1;
      speaker_q <= '0;
      time_o    <= '0;
    end else begin
      if (!cart_i[1]) boot_q <= 1'b0;

      unique case (state_q)
        StTime: begin
          if (hold_i) begin
            if (host_valid_i && ula_idle && tape_idle) begin
              by_host_q <= 1'b1;
              state_q   <= StAct;
            end
          end else if (step) begin
            time_o <= time_o + 32'd1;
            if (!stall) begin
              passed_q <= passed_q + 4'd1;
              if (passed_q + 4'd1 == cpu_len) begin
                passed_q <= '0;
                state_q  <= StSettle;
              end
            end
          end
        end
        StSettle: if (ula_idle && ay_idle && tape_idle) state_q <= StAct;
        StAct: begin
          if (act_done) begin
            by_host_q <= 1'b0;
            state_q   <= StTime;
            if (cpu_op == OpFetch && !by_host_q && addr[15:8] != '0) boot_q <= 1'b0;
            if (out_op && !addr[0]) {speaker_q, border_q} <= wdata[4:0];
            if (page_port && !locked_q) {locked_q, rom_q, shadow_q, bank_q} <= wdata[5:0];
          end
        end
        default: state_q <= StTime;
      endcase
    end
  end

  ///////////
  // Speed //
  ///////////

  // 25 MHz are 50 / 7 of a 48K's 3,500,000 Hz, or 437 / 62 of a 128K's 3,546,900 Hz. The budget may go up to 10 ms, to
  // catch up.
  localparam logic signed [24:0] MaxBudget = 25'sd15_500_000;

  logic signed [24:0] budget_q;
  logic [8:0]         cost;
  logic [6:0]         gain;

  always_comb begin
    cost = '0;
    if (step) cost = big ? 9'd437 : 9'd450;
    gain = big ? 7'd62 : 7'd63;
    if (budget_q >= MaxBudget) gain = '0;
  end

  assign go = unlimited_i | (budget_q >= 0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      budget_q <= '0;
      late_o   <= 1'b0;
    end else begin
      late_o <= ~hold_i & ~unlimited_i & (budget_q >= MaxBudget);
      if (hold_i || unlimited_i) budget_q <= '0;
      else budget_q <= budget_q + 25'(gain) - 25'(cost);
    end
  end

  logic unused;
  assign unused = ^{cpu_first, cpu_refresh, cart_i[15:2], keys_i};

endmodule
