// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The display with the VGA timing, the SDRAM and another user of the memory that never pauses. Each frame
// at the DAC's pins goes to the file frame.raw in the folder that +dir names, with 3 bytes for each pixel.

module disp_tb (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,
  output logic                   active_o,
  input  logic [24:7]            picture_i,
  output logic                   frame_end_o,

  input  logic                   load_i,      // a rising edge fills the memory from picture.hex
  input  logic                   busy_i,      // the other user is at work
  input  logic                   stall_i,     // nobody gets the memory
  output logic [15:0]            frames_o,    // frames in the file so far
  output int unsigned            visible_o,   // pixels in the last one
  output logic                   vsync_no
);

  pano_soc_pkg::mem_req_t [1:0] mem_req, ctrl_req;
  pano_soc_pkg::mem_rsp_t [1:0] mem_rsp, ctrl_rsp;
  pano_g1_pkg::sdram_req_t      sdram;
  logic [63:0]                  sdram_rdata;
  pano_g1_pkg::vga_req_t        vga_req;
  pano_g1_pkg::rgb_t            rgb, pins;
  logic                         blank_n, hsync_n;

  apb_disp u_disp (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .irq_o,
    .vga_req_i(vga_req),
    .vga_rgb_o(rgb),
    .active_o,
    .picture_i,
    .frame_end_o,
    .mem_req_o(mem_req[1]),
    .mem_rsp_i(mem_rsp[1])
  );

  vga_ctrl u_vga (
    .clk_i,
    .rst_ni,
    .req_o       (vga_req),
    .rgb_i       (active_o ? rgb : '0),
    .vga_rgb_o   (pins),
    .vga_blank_no(blank_n),
    .vga_hsync_no(hsync_n),
    .vga_vsync_no(vsync_no)
  );

  // Random reads of every length, each in a new row
  logic [24:3] addr_q;
  logic [2:0]  len_q;
  logic        valid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      valid_q <= 1'b0;
      addr_q  <= '0;
      len_q   <= '0;
    end else if (!valid_q || mem_rsp[0].ready) begin
      valid_q <= busy_i;
      addr_q  <= 22'($urandom);
      len_q   <= 3'((1 << $urandom_range(3)) - 1);
    end
  end

  assign mem_req[0] = '{valid: valid_q, addr: addr_q, len: len_q, default: '0};

  always_comb begin
    ctrl_req = mem_req;
    mem_rsp  = ctrl_rsp;
    if (stall_i) begin
      for (int unsigned i = 0; i < 2; i++) begin
        ctrl_req[i].valid = 1'b0;
        mem_rsp[i].ready  = 1'b0;
      end
    end
  end

  sdram_ctrl #(
    .NumPorts  (2),
    .InitCycles(40)
  ) u_ctrl (
    .clk_i,
    .rst_ni,
    .req_i        (ctrl_req),
    .rsp_o        (ctrl_rsp),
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

  always @(posedge load_i) $readmemh({dir, "/picture.hex"}, u_model.mem);

  int          file = 0;
  int unsigned visible_q;
  logic        vsync_q;

  // Not always_ff, because of the file.
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      frames_o  <= '0;
      visible_o <= 0;
      visible_q <= 0;
      vsync_q   <= 1'b1;
      // Before the reset, the pins may have shown something.
      if (file != 0) $fclose(file);
      file = 0;
    end else begin
      vsync_q <= vsync_no;
      if (blank_n) begin
        if (file == 0) file = $fopen({dir, "/frame.raw"}, "wb");
        $fwrite(file, "%c%c%c", pins.r, pins.g, pins.b);
        visible_q <= visible_q + 1;
      end
      if (vsync_q && !vsync_no) begin
        if (file != 0) $fclose(file);
        file = 0;
        frames_o  <= frames_o + 16'd1;
        visible_o <= visible_q;
        visible_q <= 0;
      end
    end
  end

endmodule
