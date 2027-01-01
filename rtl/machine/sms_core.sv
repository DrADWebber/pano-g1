// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The Master System, Game Gear and SG-1000 without their memory: the CPU, picture and sound units, the map of the
// memory, and the order in which they act. See docs/spec/machines.md.
//
// The CPU does one operation at a time. First comes its time: the sound unit may have to act, and a new line may begin,
// which the picture unit then draws. After that, the CPU gets its byte. So one part at a time uses the memory, and how
// long that takes makes no difference to the machine.
//
// Memory, 2 MB:
//   0x002000  RAM, 8 KB
//   0x004000  RAM of the picture unit, 16 KB
//   0x008000  RAM of the cartridge, 32 KB
//   0x100000  the cartridge, up to 1 MB
//
// cart_i: 1:0 model (0 Master System, 1 the same with 50 Hz, 2 Game Gear, 3 SG-1000), 3:2 how the cartridge works
//   (0 Sega, 1 Codemasters, 2 no banks), 4 without banks: RAM from 0x8000, 10:5 number of its 16 KB banks, less 1

module sms_core (
  input  logic               clk_i,
  input  logic               rst_ni,

  input  logic               unlimited_i,    // run as fast as possible
  input  logic               hold_i,         // the machine stands still
  output logic               idle_o,         // it does so now, and nothing uses the memory
  input  logic [15:0]        cart_i,
  // Controllers: up, down, left, right, both buttons. The first also has pause (or start), and reset.
  input  logic [7:0]         pad1_i,
  input  logic [5:0]         pad2_i,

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
  output logic [7:0]         pix_y_o,
  output logic [8:0]         pix_x_o,
  output logic [11:0]        pix_rgb_o,
  input  logic               pix_ready_i,
  output logic               frame_o,

  output logic signed [15:0] audio_l_o,
  output logic signed [15:0] audio_r_o,

  output logic [31:0]        time_o,         // T-states since the reset
  output logic               late_o          // the memory was too slow, and time was lost
);

  // StTime: the CPU has its next operation, and the time goes on. StSettle: the other parts act.
  typedef enum logic [1:0] {StStart, StTime, StSettle, StAct} state_e;

  state_e state_q;
  logic   go, tick, by_host_q, waits_q;     // waits: the CPU does, for its operation

  logic       is_pal, is_gg, is_sg, sega, codemasters, plain;
  logic [5:0] bank_mask;
  assign is_pal      = (cart_i[1:0] == 2'd1);
  assign is_gg       = (cart_i[1:0] == 2'd2);
  assign is_sg       = (cart_i[1:0] == 2'd3);
  assign sega        = (cart_i[3:2] == 2'd0);
  assign codemasters = (cart_i[3:2] == 2'd1);
  assign plain       = cart_i[3];
  assign bank_mask   = cart_i[10:5];

  /////////
  // CPU //
  /////////

  typedef enum logic [2:0] {OpFetch, OpRead, OpWrite, OpIn, OpOut, OpWork, OpInt} op_e;

  logic        cpu_first, cpu_valid, cpu_ready, irq;
  op_e         cpu_op;
  logic [2:0]  cpu_op_bits;
  logic [3:0]  cpu_len;
  logic [15:0] cpu_addr, cpu_refresh;
  logic [7:0]  cpu_wdata, rdata;
  assign cpu_op = op_e'(cpu_op_bits);

  cpu_z80 u_cpu (
    .clk_i,
    .rst_ni,
    .sega_i   (~is_sg),
    .start_i  (1'b1),
    .first_o  (cpu_first),
    .int_i    (irq),
    .nmi_i    (pad1_i[6] & ~is_gg),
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

  logic [15:0]     addr;
  logic            we, mem_op, in_op, out_op, writable, port_vdp;
  logic [7:0]      wdata;
  logic [3:0][7:0] bank_q;             // 0: what is at 0x8000
  logic [7:0]      bank;
  logic [20:0]     mem_addr;

  assign addr   = by_host_q ? host_addr_i : cpu_addr;
  assign wdata  = by_host_q ? host_wdata_i : cpu_wdata;
  assign we     = by_host_q ? host_we_i : (cpu_op inside {OpWrite, OpOut});
  assign mem_op = by_host_q | (cpu_op inside {OpFetch, OpRead, OpWrite});
  assign in_op  = ~by_host_q & (cpu_op == OpIn);
  assign out_op = ~by_host_q & (cpu_op == OpOut);

  always_comb begin
    bank     = bank_q[addr[15:14] + 2'd1];
    mem_addr = {1'b1, bank[5:0] & bank_mask, addr[13:0]};
    writable = 1'b0;
    if (plain) begin
      mem_addr = {5'b1_0000, addr};
      if (cart_i[4] && addr[15:14] == 2'b10) begin
        mem_addr = {8'h04, addr[12:0]};
        writable = 1'b1;
      end
    end else if (sega) begin
      if (addr[15:10] == '0) mem_addr = {5'b1_0000, addr};
      if (addr[15:14] == 2'b10 && bank_q[0][3]) begin
        mem_addr = {6'b00_0001, bank_q[0][2], addr[13:0]};
        writable = 1'b1;
      end
    end
    if (addr[15:14] == 2'b11) begin
      mem_addr = {8'h01, addr[12:0]};
      writable = 1'b1;
    end
  end

  logic mem_act, mem_wants;
  assign mem_wants = mem_op & (~we | writable);
  assign mem_act   = (state_q == StAct) & mem_wants;

  ///////////
  // Parts //
  ///////////

  logic        vdp_idle, vdp_start, vdp_ready, vdp_mem_valid, vdp_mem_we, psg_idle, psg_tick;
  logic [13:0] vdp_mem_addr;
  logic [7:0]  vdp_rdata, vdp_mem_wdata, vcount;
  logic [8:0]  line_q, line_last;
  logic [7:0]  line_time_q, line_time;
  logic [3:0]  psg_time_q;
  logic [4:0]  psg_time;
  logic        new_line, new_line_q, act_done, io_act;

  assign port_vdp = (addr[7:6] == 2'b10);
  assign io_act   = (state_q == StAct) & (in_op | out_op);

  sms_vdp u_vdp (
    .clk_i,
    .rst_ni,
    .model_i     (cart_i[1:0]),
    .line_start_i(vdp_start),
    .line_i      (line_q),
    .idle_o      (vdp_idle),
    .irq_o       (irq),
    .vcount_o    (vcount),
    .port_valid_i(io_act & port_vdp),
    .port_we_i   (we),
    .port_ctrl_i (addr[0]),
    .port_wdata_i(wdata),
    .port_ready_o(vdp_ready),
    .port_rdata_o(vdp_rdata),
    .mem_valid_o (vdp_mem_valid),
    .mem_we_o    (vdp_mem_we),
    .mem_addr_o  (vdp_mem_addr),
    .mem_wdata_o (vdp_mem_wdata),
    .mem_ready_i (mem_ready_i & ~mem_act),
    .mem_rdata_i,
    .pix_valid_o,
    .pix_y_o,
    .pix_x_o,
    .pix_rgb_o,
    .pix_ready_i
  );

  sms_psg u_psg (
    .clk_i,
    .rst_ni,
    .ti_i       (is_sg),
    .tick_i     (psg_tick),
    .idle_o     (psg_idle),
    .we_i       (io_act & out_op & (addr[7:6] == 2'b01)),
    .stereo_we_i(io_act & out_op & is_gg & (addr[7:0] == 8'd6)),
    .wdata_i    (wdata),
    .audio_l_o,
    .audio_r_o
  );

  assign mem_valid_o = mem_act | vdp_mem_valid;
  assign mem_we_o    = mem_act ? we : vdp_mem_we;
  assign mem_addr_o  = mem_act ? mem_addr : {7'h01, vdp_mem_addr};
  assign mem_wdata_o = mem_act ? wdata : vdp_mem_wdata;

  // The controllers are 0 for what is held down. The second one starts in the first port.
  logic [7:0] control_q, port_pads, port_more, hcount;
  logic [7:0] pixels;
  assign port_pads = ~{pad2_i[1:0] & {2{~is_gg}}, pad1_i[5:0]};
  assign port_more = is_gg ? 8'hFF : {control_q[3] | control_q[7], control_q[1] | control_q[5],
                                      1'b1, ~pad1_i[7], ~pad2_i[5:2]};
  // Three quarters of the T-states, with a jump
  assign pixels = 8'((10'(line_time_q) + {1'b0, line_time_q, 1'b0}) >> 2);
  assign hcount = (pixels > 8'h93) ? pixels + 8'h55 : pixels;

  always_comb begin
    rdata = 8'hFF;
    if (mem_op) begin
      rdata = mem_rdata_i;
    end else if (in_op) begin
      unique case ({addr[7:6], addr[0]})
        3'b010:         rdata = vcount;
        3'b011:         rdata = hcount;
        3'b100, 3'b101: rdata = vdp_rdata;
        3'b110:         rdata = port_pads;
        3'b111:         rdata = port_more;
        default:        rdata = 8'hFF;
      endcase
      if (is_gg && addr[7:3] == '0 && addr[2:0] != 3'd7) begin
        unique case (addr[2:0])
          3'd0:       rdata = {~pad1_i[6], 7'h40};
          3'd1:       rdata = 8'h7F;
          3'd3, 3'd5: rdata = 8'h00;
          default:    rdata = 8'hFF;
        endcase
      end
    end
  end

  assign act_done = (state_q == StAct) &
                    (mem_wants ? mem_ready_i : ((in_op | out_op) & port_vdp) ? vdp_ready : 1'b1);

  //////////////
  // Sequence //
  //////////////

  localparam logic [8:0] LineTime = 9'd228;

  assign line_time = 8'(9'(line_time_q) + 9'(cpu_len) - (new_line ? LineTime : 9'd0));
  assign new_line  = (9'(line_time_q) + 9'(cpu_len) >= LineTime);
  assign psg_time  = {1'b0, psg_time_q} + {1'b0, cpu_len};
  assign line_last = is_pal ? 9'd312 : 9'd261;

  assign tick         = (state_q == StTime) & cpu_valid & go & ~hold_i & psg_idle;
  assign psg_tick     = tick & psg_time[4];
  assign vdp_start    = (state_q == StSettle) & new_line_q & vdp_idle;
  assign cpu_ready    = act_done & ~by_host_q;
  assign host_ready_o = act_done & by_host_q;
  assign host_rdata_o = rdata;
  assign frame_o      = vdp_start & (line_q == (is_pal ? 9'd240 : 9'd232));
  assign idle_o       = hold_i & (state_q == StTime) & vdp_idle & psg_idle & ~host_valid_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= StStart;
      by_host_q   <= 1'b0;
      waits_q     <= 1'b0;
      bank_q      <= '0;
      control_q   <= '1;
      line_q      <= '0;
      line_time_q <= '0;
      psg_time_q  <= '0;
      new_line_q  <= 1'b0;
      time_o      <= '0;
    end else begin
      if (vdp_start) new_line_q <= 1'b0;

      unique case (state_q)
        StStart: begin
          bank_q     <= {codemasters ? 8'd0 : 8'd2, 8'd1, 8'd0, 8'd0};
          new_line_q <= 1'b1;
          state_q    <= StSettle;
        end
        StTime: begin
          if (hold_i) begin
            if (host_valid_i) begin
              by_host_q <= 1'b1;
              state_q   <= StAct;
            end
          end else if (tick) begin
            waits_q     <= 1'b1;
            time_o      <= time_o + 32'(cpu_len);
            line_time_q <= line_time;
            psg_time_q  <= psg_time[3:0];
            new_line_q  <= new_line;
            if (new_line) line_q <= (line_q == line_last) ? '0 : line_q + 9'd1;
            state_q <= (new_line || in_op || out_op) ? StSettle : StAct;
          end
        end
        StSettle: if (vdp_idle && psg_idle && !new_line_q) state_q <= waits_q ? StAct : StTime;
        StAct: begin
          if (act_done) begin
            by_host_q <= 1'b0;
            waits_q   <= 1'b0;
            state_q   <= StTime;
            for (int unsigned i = 0; i < 4; i++) begin
              if (mem_op && we && (sega ? addr == 16'hFFFC + 16'(i) :
                                   codemasters && i != 0 && addr == {2'(i - 1), 14'd0})) begin
                bank_q[i] <= wdata;
              end
            end
            if (out_op && addr[7:6] == 2'b00 && addr[0]) control_q <= wdata;
          end
        end
        default: state_q <= StTime;
      endcase
    end
  end

  ///////////
  // Speed //
  ///////////

  // 25 MHz are 440 / 63 of the original's 3,579,545 Hz, or 437 / 62 of 3,546,893 Hz. The budget may go up to 10 ms, to
  // catch up.
  localparam logic signed [24:0] MaxBudget = 25'sd15_750_000;

  logic signed [24:0] budget_q;
  logic [12:0]        cost;
  logic [6:0]         gain;

  always_comb begin
    cost = '0;
    if (tick) cost = 13'(cpu_len) * (is_pal ? 13'd437 : 13'd440);
    gain = is_pal ? 7'd62 : 7'd63;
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
  assign unused = ^{cpu_first, control_q[6], control_q[4], control_q[2], control_q[0],
                    cpu_refresh, cart_i[15:11], bank[7:6]};

endmodule
