// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Sound for the WM8750 codec: 16 bits, stereo, 48,828 samples a second (25 MHz / 512). The samples come from the CPU or
// from the emulated machine, through a buffer of 512.
//
//   0x0 CTRL     0 play, 1 from the machine, 2 interrupt while there is room for 256 samples
//   0x4 STATUS   9:0 samples in the buffer, 16 it ran empty (write 1 to clear)
//   0x8 DATA     a sample to play: 15:0 left, 31:16 right. Without room for it, it is lost
//   0xC I2C      the codec's control lines: 0 SCL, 1 SDA, where 1 lets go; 8 SCL and 9 SDA as they are
//
// The codec gets 12.5 MHz, which is 256 clocks for each sample, and is the slave. The format is I2S with 32 bits for each
// channel. A filter removes what does not change, because the board's speaker is connected without a capacitor.

module apb_audio (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  // From the machine, which cannot wait
  input  logic                   machine_valid_i,
  input  logic [31:0]            machine_data_i,

  // To the codec
  output pano_g1_pkg::audio_t    audio_o,
  output pano_g1_pkg::pad_out_t  scl_o,
  input  logic                   scl_i,
  output pano_g1_pkg::pad_out_t  sda_o,
  input  logic                   sda_i
);

  ///////////////
  // Registers //
  ///////////////

  logic       play_q, machine_q, irq_en_q, empty_q, scl_q, sda_q;
  logic       wr, clear, ran_empty;
  logic [1:0] lines;
  logic [9:0] level_q;

  assign wr    = apb_i.psel & apb_i.penable & apb_i.pwrite & (apb_i.paddr[11:4] == '0);
  assign clear = ~play_q | (wr & (apb_i.paddr[3:2] == 2'd0) & (apb_i.pwdata[1] != machine_q));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {irq_en_q, machine_q, play_q} <= '0;
      empty_q        <= 1'b0;
      {sda_q, scl_q} <= '1;
    end else begin
      if (wr) begin
        unique case (apb_i.paddr[3:2])
          2'd0: {irq_en_q, machine_q, play_q} <= apb_i.pwdata[2:0];
          2'd1: if (apb_i.pwdata[16]) empty_q <= 1'b0;
          2'd3: {sda_q, scl_q} <= apb_i.pwdata[1:0];
          default: ;
        endcase
      end
      if (ran_empty) empty_q <= 1'b1;
    end
  end

  prim_flop_2sync #(
    .Width     (2),
    .ResetValue(2'b11)
  ) u_sync (
    .clk_i,
    .rst_ni,
    .d_i({sda_i, scl_i}),
    .q_o(lines)
  );

  assign scl_o = '{o: 1'b0, oe: ~scl_q};
  assign sda_o = '{o: 1'b0, oe: ~sda_q};
  assign irq_o = irq_en_q & play_q & ~machine_q & (level_q <= 10'd256);

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;
  always_comb begin
    unique case (apb_i.paddr[3:2])
      2'd0:    apb_o.prdata = 32'({irq_en_q, machine_q, play_q});
      2'd1:    apb_o.prdata = {15'd0, empty_q, 6'd0, level_q};
      2'd3:    apb_o.prdata = {22'd0, lines, 6'd0, sda_q, scl_q};
      default: apb_o.prdata = '0;
    endcase
    if (apb_i.paddr[11:4] != '0) apb_o.prdata = '0;
  end

  ////////////
  // Buffer //
  ////////////

  logic        push, pop;
  logic [8:0]  wptr_q, rptr_q;
  logic [31:0] head;

  assign push = play_q & (level_q != 10'd512) &
                (machine_q ? machine_valid_i : (wr & (apb_i.paddr[3:2] == 2'd2)));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wptr_q  <= '0;
      rptr_q  <= '0;
      level_q <= '0;
    end else if (clear) begin
      wptr_q  <= '0;
      rptr_q  <= '0;
      level_q <= '0;
    end else begin
      wptr_q  <= wptr_q + 9'(push);
      rptr_q  <= rptr_q + 9'(pop);
      level_q <= level_q + 10'(push) - 10'(pop);
    end
  end

  prim_ram_1r1w_2clk #(
    .Depth(512)
  ) u_ram (
    .clk_w_i (clk_i),
    .w_en_i  (push),
    .w_addr_i(wptr_q),
    .w_data_i(machine_q ? machine_data_i : apb_i.pwdata),
    .clk_r_i (clk_i),
    .r_en_i  (pop),
    .r_addr_i(rptr_q),
    .r_data_o(head)
  );

  ////////////
  // Output //
  ////////////

  // One sample takes 512 clocks. The next one is fetched and filtered near the end of that.
  logic [8:0]         beat_q;
  logic               running_q;           // the buffer has been filled
  logic signed [15:0] now_l_q, now_r_q;    // what the source plays
  logic signed [25:0] mean_l_q, mean_r_q;  // its average, times 1024
  logic [15:0]        next_l_q, next_r_q;
  logic [31:0]        shift_q;

  localparam logic [8:0] BeatPop = 9'd480;

  // The machine is up to 10 ms late now and then, so it starts with half a buffer.
  assign pop       = (beat_q == BeatPop) & (level_q != '0) &
                     (running_q | ~machine_q | (level_q >= 10'd256));
  assign ran_empty = (beat_q == BeatPop) & (level_q == '0) & running_q;

  // The channels take turns.
  logic signed [15:0] now, mean, out;
  logic signed [16:0] diff;
  logic signed [25:0] mean_new;
  logic               right;
  assign right    = (beat_q == BeatPop + 9'd3);
  assign now      = right ? now_r_q : now_l_q;
  assign mean     = right ? mean_r_q[25:10] : mean_l_q[25:10];
  assign diff     = 17'(now) - 17'(mean);
  assign mean_new = (right ? mean_r_q : mean_l_q) + 26'(diff);
  always_comb begin
    out = diff[15:0];
    if (diff[16] != diff[15]) out = {diff[16], {15{~diff[16]}}};
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      beat_q    <= '0;
      running_q <= 1'b0;
      now_l_q   <= '0;
      now_r_q   <= '0;
      mean_l_q  <= '0;
      mean_r_q  <= '0;
      next_l_q  <= '0;
      next_r_q  <= '0;
      shift_q   <= '0;
      audio_o   <= '0;
    end else begin
      beat_q <= beat_q + 9'd1;

      if (pop) running_q <= 1'b1;
      if (ran_empty || clear) running_q <= 1'b0;

      // Without a new sample, the last one stays, and the filter lets it fade.
      if (beat_q == BeatPop + 9'd1) begin
        if (running_q) {now_r_q, now_l_q} <= head;
        if (!play_q) {now_r_q, now_l_q} <= '0;
      end
      if (beat_q == BeatPop + 9'd2) begin
        mean_l_q <= mean_new;
        next_l_q <= out;
      end
      if (right) begin
        mean_r_q <= mean_new;
        next_r_q <= out;
      end

      // The data and the channel change when the bit clock falls. The first bit comes one bit clock after the channel.
      audio_o.mclk <= beat_q[0];
      audio_o.bclk <= beat_q[2];
      if (beat_q[2:0] == '0) begin
        audio_o.lrc  <= beat_q[8];
        audio_o.data <= shift_q[31];
        shift_q      <= {shift_q[30:0], 1'b0};
        if (beat_q[7:3] == '0) shift_q <= {beat_q[8] ? next_r_q : next_l_q, 16'd0};
      end
    end
  end

  logic unused;
  assign unused = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pstrb, apb_i.pwdata[15:3]};

endmodule
