// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The sound block with a model of the codec, and a machine that plays a tone. The machine stops for a random time now and
// then, and afterwards runs faster until it has caught up.

module audio_tb (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  input  int unsigned            gain_i,
  input  int unsigned            cost_i,
  input  int unsigned            tone_i,         // Hz
  input  int unsigned            stall_i,        // the longest stop, in clocks

  output logic                   valid_o,
  output logic signed [15:0]     left_o,
  output logic signed [15:0]     right_o,
  output logic                   on_o,
  output int unsigned            writes_o,
  output int unsigned            frame_o
);

  /////////////
  // Machine //
  /////////////

  int                 budget_q, stop_q;
  longint             time_q;
  logic [1:0]         hurry_q;
  logic               sound_valid;
  int                 passes;             // clocks of the machine that pass now
  logic [31:0]        sound;
  logic signed [15:0] tone_l, tone_r;
  real                phase;

  // A fast machine, such as the Lynx, does several of its clocks in one of ours.
  always_comb begin
    passes = 0;
    if (budget_q >= 0 && stop_q == 0 && hurry_q == '0) begin
      passes = 1;
      if (cost_i < 4 * gain_i) begin
        passes = (budget_q >= 7 * int'(cost_i)) ? 8 : 1 + budget_q / int'(cost_i);
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      budget_q <= 0;
      stop_q   <= 0;
      time_q   <= 0;
      hurry_q  <= '0;
    end else begin
      hurry_q  <= hurry_q + 2'd1;
      budget_q <= budget_q + int'(gain_i) - passes * int'(cost_i);
      time_q   <= time_q + longint'(passes);
      if (stop_q != 0) stop_q <= stop_q - 1;
      else if (stall_i != 0 && budget_q < int'(cost_i) && $urandom_range(20000) == 0) begin
        stop_q <= int'($urandom_range(stall_i));
      end
    end
  end

  // The right channel is a quarter of the left one, and both have an offset.
  assign phase  = 2.0 * 3.14159265358979 * real'(tone_i) * real'(time_q) *
                  real'(cost_i) / real'(gain_i) / 25.0e6;
  assign tone_l = 16'($rtoi(12000.0 * $sin(phase)) + 9000);
  assign tone_r = 16'($rtoi(3000.0 * $sin(phase)) - 5000);

  machine_sound u_sound (
    .clk_i,
    .rst_ni,
    .passed_i (5'(passes)),
    .gain_i   (16'(gain_i)),
    .cost_i   (16'(cost_i)),
    .audio_l_i(tone_l),
    .audio_r_i(tone_r),
    .valid_o  (sound_valid),
    .audio_l_o(sound[15:0]),
    .audio_r_o(sound[31:16])
  );

  //////////////////////
  // Block and codec //
  //////////////////////

  pano_g1_pkg::audio_t   audio;
  pano_g1_pkg::pad_out_t scl, sda;
  logic                  codec_low, sda_line;

  assign sda_line = ~sda.oe & ~codec_low;

  apb_audio u_audio (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .irq_o,
    .machine_valid_i(sound_valid),
    .machine_data_i (sound),
    .audio_o        (audio),
    .scl_o          (scl),
    .scl_i          (~scl.oe),
    .sda_o          (sda),
    .sda_i          (sda_line)
  );

  codec_model u_codec (
    .clk_i,
    .mclk_i  (audio.mclk),
    .bclk_i  (audio.bclk),
    .lrc_i   (audio.lrc),
    .data_i  (audio.data),
    .scl_i   (~scl.oe),
    .sda_i   (sda_line),
    .sda_oe_o(codec_low),
    .valid_o,
    .left_o,
    .right_o,
    .on_o,
    .writes_o,
    .frame_o
  );

endmodule
