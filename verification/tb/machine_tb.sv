// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// An emulated machine, the display and the SDRAM, connected as in pano_soc. The files are in the folder that
// +dir names: memory.hex goes into the SDRAM, dump.hex comes from it, and frame.raw has the last frame at the
// DAC's pins with 3 bytes for each pixel.

module machine_tb (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  input  pano_soc_pkg::apb_req_t disp_apb_i,
  output pano_soc_pkg::apb_rsp_t disp_apb_o,

  input  logic                   load_i,      // a rising edge fills the memory
  input  logic                   dump_i,      // and this one writes the machine's 2 MB to the file
  output logic [15:0]            frames_o,    // of the monitor, in the file so far
  output logic [15:0]            shown_o      // the number of the machine's picture in the file
);

  pano_soc_pkg::mem_req_t [2:0] mem_req;
  pano_soc_pkg::mem_rsp_t [2:0] mem_rsp;
  pano_g1_pkg::sdram_req_t      sdram;
  logic [63:0]                  sdram_rdata;
  pano_g1_pkg::vga_req_t        vga_req;
  pano_g1_pkg::rgb_t            rgb, pins;
  logic                         active, blank_n, hsync_n, vsync_n, frame_end;
  logic [24:7]                  picture;
  logic                         sound_valid;
  logic [31:0]                  sound_data;

  apb_machine #(
    .Machine(pano_soc_pkg::MachineLynx)
  ) u_machine (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .shown_i      (frame_end),
    .picture_o    (picture),
    .sound_valid_o(sound_valid),
    .sound_data_o (sound_data),
    .cache_req_o  (mem_req[1]),
    .cache_rsp_i  (mem_rsp[1]),
    .picture_req_o(mem_req[2]),
    .picture_rsp_i(mem_rsp[2])
  );

  // The display takes a new picture at the end of each frame, before vsync.
  logic [15:0] showing_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      showing_q <= '0;
      shown_o   <= '0;
    end else if (frame_end) begin
      showing_q <= u_machine.pictures_q;
      shown_o   <= showing_q;
    end
  end

  apb_disp u_disp (
    .clk_i,
    .rst_ni,
    .apb_i      (disp_apb_i),
    .apb_o      (disp_apb_o),
    .irq_o      (),
    .vga_req_i  (vga_req),
    .vga_rgb_o  (rgb),
    .active_o   (active),
    .picture_i  (picture),
    .frame_end_o(frame_end),
    .mem_req_o  (mem_req[0]),
    .mem_rsp_i  (mem_rsp[0])
  );

  vga_ctrl u_vga (
    .clk_i,
    .rst_ni,
    .req_o       (vga_req),
    .rgb_i       (active ? rgb : '0),
    .vga_rgb_o   (pins),
    .vga_blank_no(blank_n),
    .vga_hsync_no(hsync_n),
    .vga_vsync_no(vsync_n)
  );

  sdram_ctrl #(
    .NumPorts  (3),
    .InitCycles(40)
  ) u_ctrl (
    .clk_i,
    .rst_ni,
    .req_i        (mem_req),
    .rsp_o        (mem_rsp),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model u_model (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

  string dir;
  initial if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir is missing");

  always @(posedge load_i) $readmemh({dir, "/memory.hex"}, u_model.mem);
  always @(posedge dump_i) $writememh({dir, "/dump.hex"}, u_model.mem, 0, 512 * 1024 - 1);

  int   file = 0;
  logic vsync_q;

  // Not always_ff, because of the file.
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      frames_o <= '0;
      vsync_q  <= 1'b1;
      // Before the reset, the pins may have shown something.
      if (file != 0) $fclose(file);
      file = 0;
    end else begin
      vsync_q <= vsync_n;
      if (blank_n) begin
        if (file == 0) file = $fopen({dir, "/frame.raw"}, "wb");
        $fwrite(file, "%c%c%c", pins.r, pins.g, pins.b);
      end
      if (vsync_q && !vsync_n) begin
        if (file != 0) $fclose(file);
        file = 0;
        frames_o <= frames_o + 16'd1;
      end
    end
  end

endmodule
