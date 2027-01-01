// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// An emulated machine with its cache, its picture buffers and the host's registers. See docs/spec/machines.md.
//
//   0x00 CTRL     0 run, 1 hold, 2 as fast as possible
//   0x04 MEMORY   where the machine's memory is, a multiple of 2 MB
//   0x08 PICTURE  where the three picture buffers are, a multiple of 1 MB
//   0x0C INPUT    what the player holds down. The meaning depends on the machine
//   0x10 CART     about the cartridge. The meaning depends on the machine
//   0x14 STATUS   0 stopped, 1 fell behind (write 1 to clear); 15:8 the kind of machine; 31:16 counts pictures
//   0x18 TIME     clocks of the original since the start
//   0x1C ACCESS   15:0 address, 23:16 data, 24 write; reading: 23:16 data, 31 busy
//   0x20 KEYS0    the keyboard, if the machine has one: 1 for a key that is down
//   0x24 KEYS1
//
// The machine stops between two cycles of its CPU, without "run" or with "hold". All its data is then written
// to the SDRAM, and STOPPED becomes 1. Without "run", the machine also goes back to its reset. While it is
// held, ACCESS does what its CPU could do.

module apb_machine #(
  parameter pano_soc_pkg::machine_e Machine    = pano_soc_pkg::MachineLynx,
  parameter int unsigned            CacheBytes = 4096
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,

  input  logic                   shown_i,      // from the display
  output logic [24:7]            picture_o,    // what it should show

  output logic                   sound_valid_o,
  output logic [31:0]            sound_data_o, // a sample: right and left

  output pano_soc_pkg::mem_req_t cache_req_o,
  input  pano_soc_pkg::mem_rsp_t cache_rsp_i,
  output pano_soc_pkg::mem_req_t picture_req_o,
  input  pano_soc_pkg::mem_rsp_t picture_rsp_i
);

  ///////////////
  // Registers //
  ///////////////

  logic         run_q, hold_q, fast_q, late_q;
  logic [24:21] memory_q;
  logic [24:20] picture_q;
  logic [15:0]  input_q, cart_q, pictures_q;
  logic [63:0]  keys_q;
  logic         access_q, access_we_q;
  logic [15:0]  access_addr_q;
  logic [7:0]   access_data_q;

  logic         known, wr, late, frame, flushed, access_ready;
  logic [7:0]   access_rdata;
  logic [31:0]  machine_time;

  assign known = (apb_i.paddr[11:2] <= 10'd9);
  assign wr    = apb_i.psel & apb_i.penable & apb_i.pwrite & known;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {run_q, hold_q, fast_q, late_q} <= '0;
      memory_q      <= '0;
      picture_q     <= '0;
      input_q       <= '0;
      cart_q        <= '0;
      keys_q        <= '0;
      pictures_q    <= '0;
      access_q      <= 1'b0;
      access_we_q   <= 1'b0;
      access_addr_q <= '0;
      access_data_q <= '0;
    end else begin
      if (wr) begin
        unique case (apb_i.paddr[5:2])
          4'd0: {fast_q, hold_q, run_q} <= apb_i.pwdata[2:0];
          4'd1: memory_q  <= apb_i.pwdata[24:21];
          4'd2: picture_q <= apb_i.pwdata[24:20];
          4'd3: input_q   <= apb_i.pwdata[15:0];
          4'd4: cart_q    <= apb_i.pwdata[15:0];
          4'd5: if (apb_i.pwdata[1]) late_q <= 1'b0;
          4'd7: begin
            if (!access_q) begin
              access_q <= run_q & hold_q;
              {access_we_q, access_data_q, access_addr_q} <= apb_i.pwdata[24:0];
            end
          end
          4'd8: keys_q[31:0]  <= apb_i.pwdata;
          4'd9: keys_q[63:32] <= apb_i.pwdata;
          default: ;
        endcase
      end
      if (access_q && access_ready) begin
        access_q <= 1'b0;
        if (!access_we_q) access_data_q <= access_rdata;
      end
      if (late) late_q <= 1'b1;
      if (frame) pictures_q <= pictures_q + 16'd1;
    end
  end

  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;

  always_comb begin
    unique case (apb_i.paddr[5:2])
      4'd0:    apb_o.prdata = 32'({fast_q, hold_q, run_q});
      4'd1:    apb_o.prdata = {7'd0, memory_q, 21'd0};
      4'd2:    apb_o.prdata = {7'd0, picture_q, 20'd0};
      4'd3:    apb_o.prdata = 32'(input_q);
      4'd4:    apb_o.prdata = 32'(cart_q);
      4'd5:    apb_o.prdata = {pictures_q, Machine, 6'd0, late_q, flushed & ~access_q};
      4'd6:    apb_o.prdata = machine_time;
      4'd8:    apb_o.prdata = keys_q[31:0];
      4'd9:    apb_o.prdata = keys_q[63:32];
      default: apb_o.prdata = {access_q, 7'd0, access_data_q, access_addr_q};
    endcase
    if (!known) apb_o.prdata = '0;
  end

  ////////////////////
  // Start and stop //
  ////////////////////

  logic core_rst_nq, core_idle, held;

  assign held = hold_q | ~run_q;

  // The reset waits until the memory has everything.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      core_rst_nq <= 1'b0;
    end else if (run_q) begin
      core_rst_nq <= 1'b1;
    end else if (flushed) begin
      core_rst_nq <= 1'b0;
    end
  end

  /////////////
  // Machine //
  /////////////

  logic        mem_valid, mem_we, mem_ready;
  logic [20:0] mem_addr;
  logic [7:0]  mem_wdata, mem_rdata;
  logic        pix_valid, pix_ready;
  logic [7:0]  pix_y;
  logic [8:0]  pix_x;
  logic [11:0] pix_rgb;

  // Clocks of the original that pass now, while its sound is this. For its speed, see machine_sound.
  logic signed [15:0] audio_l, audio_r;
  logic [4:0]         passed;
  logic [15:0]        gain, cost;
  logic [31:0]        time_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      time_q <= '0;
    end else begin
      time_q <= machine_time;
    end
  end

  if (Machine == pano_soc_pkg::MachineLynx) begin : gen_lynx
    // Its time advances in long steps, but the sound chip goes through them.
    logic signed [10:0] sound_l, sound_r;
    logic [3:0]         ticks;

    assign pix_y[7]  = 1'b0;
    assign pix_x[8]  = 1'b0;
    assign audio_l   = {sound_l, 5'd0};
    assign audio_r   = {sound_r, 5'd0};
    assign passed    = {1'b0, ticks};
    assign gain      = 16'd16;
    assign cost      = 16'd25;

    lynx_core u_core (
      .clk_i,
      .rst_ni      (core_rst_nq),
      .unlimited_i (fast_q),
      .hold_i      (held),
      .idle_o      (core_idle),
      .page_bits_i (cart_q[7:0]),
      .joystick_i  (input_q[7:0]),
      .switches_i  (input_q[15:8]),
      .host_valid_i(access_q),
      .host_we_i   (access_we_q),
      .host_addr_i (access_addr_q),
      .host_wdata_i(access_data_q),
      .host_ready_o(access_ready),
      .host_rdata_o(access_rdata),
      .mem_valid_o (mem_valid),
      .mem_we_o    (mem_we),
      .mem_addr_o  (mem_addr),
      .mem_wdata_o (mem_wdata),
      .mem_ready_i (mem_ready),
      .mem_rdata_i (mem_rdata),
      .pix_valid_o (pix_valid),
      .pix_y_o     (pix_y[6:0]),
      .pix_x_o     (pix_x[7:0]),
      .pix_rgb_o   (pix_rgb),
      .pix_ready_i (pix_ready),
      .frame_o     (frame),
      .passed_o    (ticks),
      .audio_l_o   (sound_l),
      .audio_r_o   (sound_r),
      .time_o      (machine_time),
      .late_o      (late)
    );

    logic unused_lynx;
    assign unused_lynx = ^{cart_q[15:8], keys_q, time_q};
  end else if (Machine == pano_soc_pkg::MachineC64) begin : gen_c64
    c64_core u_core (
      .clk_i,
      .rst_ni      (core_rst_nq),
      .unlimited_i (fast_q),
      .hold_i      (held),
      .idle_o      (core_idle),
      .cart_i      (cart_q),
      .keys_i      (keys_q),
      .joy1_i      (input_q[4:0]),
      .joy2_i      (input_q[12:8]),
      .restore_i   (input_q[15]),
      .host_valid_i(access_q),
      .host_we_i   (access_we_q),
      .host_addr_i (access_addr_q),
      .host_wdata_i(access_data_q),
      .host_ready_o(access_ready),
      .host_rdata_o(access_rdata),
      .mem_valid_o (mem_valid),
      .mem_we_o    (mem_we),
      .mem_addr_o  (mem_addr),
      .mem_wdata_o (mem_wdata),
      .mem_ready_i (mem_ready),
      .mem_rdata_i (mem_rdata),
      .pix_valid_o (pix_valid),
      .pix_y_o     (pix_y),
      .pix_x_o     (pix_x),
      .pix_rgb_o   (pix_rgb),
      .pix_ready_i (pix_ready),
      .frame_o     (frame),
      .audio_o     (audio_l),
      .time_o      (machine_time),
      .late_o      (late)
    );
    assign audio_r = audio_l;
    assign passed  = core_rst_nq ? 5'(machine_time - time_q) : '0;
    assign gain    = 16'd179;
    assign cost    = 16'd4542;
  end else if (Machine == pano_soc_pkg::MachineNes) begin : gen_nes
    logic [14:0] audio;

    nes_core u_core (
      .clk_i,
      .rst_ni      (core_rst_nq),
      .unlimited_i (fast_q),
      .hold_i      (held),
      .idle_o      (core_idle),
      .cart_i      (cart_q),
      .pad1_i      (input_q[7:0]),
      .pad2_i      (input_q[15:8]),
      .host_valid_i(access_q),
      .host_we_i   (access_we_q),
      .host_addr_i (access_addr_q),
      .host_wdata_i(access_data_q),
      .host_ready_o(access_ready),
      .host_rdata_o(access_rdata),
      .mem_valid_o (mem_valid),
      .mem_we_o    (mem_we),
      .mem_addr_o  (mem_addr),
      .mem_wdata_o (mem_wdata),
      .mem_ready_i (mem_ready),
      .mem_rdata_i (mem_rdata),
      .pix_valid_o (pix_valid),
      .pix_y_o     (pix_y),
      .pix_x_o     (pix_x),
      .pix_rgb_o   (pix_rgb),
      .pix_ready_i (pix_ready),
      .frame_o     (frame),
      .audio_o     (audio),
      .time_o      (machine_time),
      .late_o      (late)
    );
    assign audio_l = {1'b0, audio};
    assign audio_r = {1'b0, audio};
    assign passed  = core_rst_nq ? 5'(machine_time - time_q) : '0;
    assign gain    = 16'd63;
    assign cost    = 16'd880;

    logic unused_nes;
    assign unused_nes = ^keys_q;
  end else if (Machine == pano_soc_pkg::MachineSms) begin : gen_sms
    sms_core u_core (
      .clk_i,
      .rst_ni      (core_rst_nq),
      .unlimited_i (fast_q),
      .hold_i      (held),
      .idle_o      (core_idle),
      .cart_i      (cart_q),
      .pad1_i      (input_q[7:0]),
      .pad2_i      (input_q[13:8]),
      .host_valid_i(access_q),
      .host_we_i   (access_we_q),
      .host_addr_i (access_addr_q),
      .host_wdata_i(access_data_q),
      .host_ready_o(access_ready),
      .host_rdata_o(access_rdata),
      .mem_valid_o (mem_valid),
      .mem_we_o    (mem_we),
      .mem_addr_o  (mem_addr),
      .mem_wdata_o (mem_wdata),
      .mem_ready_i (mem_ready),
      .mem_rdata_i (mem_rdata),
      .pix_valid_o (pix_valid),
      .pix_y_o     (pix_y),
      .pix_x_o     (pix_x),
      .pix_rgb_o   (pix_rgb),
      .pix_ready_i (pix_ready),
      .frame_o     (frame),
      .audio_l_o   (audio_l),
      .audio_r_o   (audio_r),
      .time_o      (machine_time),
      .late_o      (late)
    );

    assign passed = core_rst_nq ? 5'(machine_time - time_q) : '0;
    assign gain   = (cart_q[1:0] == 2'd1) ? 16'd62 : 16'd63;
    assign cost   = (cart_q[1:0] == 2'd1) ? 16'd437 : 16'd440;

    logic unused_sms;
    assign unused_sms = ^{input_q[15:14], keys_q};
  end else if (Machine == pano_soc_pkg::MachineZx) begin : gen_zx
    logic [14:0] audio;

    zx_core u_core (
      .clk_i,
      .rst_ni      (core_rst_nq),
      .unlimited_i (fast_q),
      .hold_i      (held),
      .idle_o      (core_idle),
      .cart_i      (cart_q),
      .keys_i      (keys_q),
      .joystick_i  (input_q[4:0]),
      .play_i      (input_q[5]),
      .rewind_i    (input_q[6]),
      .host_valid_i(access_q),
      .host_we_i   (access_we_q),
      .host_addr_i (access_addr_q),
      .host_wdata_i(access_data_q),
      .host_ready_o(access_ready),
      .host_rdata_o(access_rdata),
      .mem_valid_o (mem_valid),
      .mem_we_o    (mem_we),
      .mem_addr_o  (mem_addr),
      .mem_wdata_o (mem_wdata),
      .mem_ready_i (mem_ready),
      .mem_rdata_i (mem_rdata),
      .pix_valid_o (pix_valid),
      .pix_y_o     (pix_y),
      .pix_x_o     (pix_x),
      .pix_rgb_o   (pix_rgb),
      .pix_ready_i (pix_ready),
      .frame_o     (frame),
      .audio_o     (audio),
      .time_o      (machine_time),
      .late_o      (late)
    );

    assign audio_l = {1'b0, audio};
    assign audio_r = {1'b0, audio};
    assign passed  = core_rst_nq ? 5'(machine_time - time_q) : '0;
    assign gain    = cart_q[0] ? 16'd62 : 16'd63;
    assign cost    = cart_q[0] ? 16'd437 : 16'd450;

    logic unused_zx;
    assign unused_zx = ^input_q[15:7];
  end else begin : gen_none
    $error("This machine does not exist yet.");
  end

  machine_sound u_sound (
    .clk_i,
    .rst_ni,
    .passed_i (passed),
    .gain_i   (gain),
    .cost_i   (cost),
    .audio_l_i(audio_l),
    .audio_r_i(audio_r),
    .valid_o  (sound_valid_o),
    .audio_l_o(sound_data_o[15:0]),
    .audio_r_o(sound_data_o[31:16])
  );

  machine_cache #(
    .AddrWidth(21),
    .SizeBytes(CacheBytes)
  ) u_cache (
    .clk_i,
    .rst_ni,
    .base_i   (memory_q),
    .valid_i  (mem_valid),
    .we_i     (mem_we),
    .addr_i   (mem_addr),
    .wdata_i  (mem_wdata),
    .ready_o  (mem_ready),
    .rdata_o  (mem_rdata),
    .flush_i  (held & (core_idle | ~core_rst_nq) & ~access_q),
    .flushed_o(flushed),
    .mem_req_o(cache_req_o),
    .mem_rsp_i(cache_rsp_i)
  );

  machine_picture u_picture (
    .clk_i,
    .rst_ni,
    .base_i     (picture_q),
    .pix_valid_i(pix_valid),
    .pix_y_i    (pix_y),
    .pix_x_i    (pix_x),
    .pix_rgb_i  (pix_rgb),
    .pix_ready_o(pix_ready),
    .frame_i    (frame),
    .shown_i,
    .show_o     (picture_o[24:18]),
    .mem_req_o  (picture_req_o),
    .mem_rsp_i  (picture_rsp_i)
  );
  assign picture_o[17:7] = '0;

  logic unused;
  assign unused = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pstrb};

endmodule
