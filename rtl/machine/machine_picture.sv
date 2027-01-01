// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Writes the picture of an emulated machine into the SDRAM, for apb_disp to show.
//
// There are three frame buffers of 256 KB. The machine draws into one, the display shows another, and the
// third holds the last complete picture. So the two can have different frame rates, and a picture is
// never shown half drawn.
//
// Pixels have 16 bits: 4 each of red, green and blue in the lower 12. A line starts every 1024 bytes.

module machine_picture (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic [24:20]           base_i,       // of the frame buffers
  input  logic                   pix_valid_i,
  input  logic [7:0]             pix_y_i,
  input  logic [8:0]             pix_x_i,      // from left to right, with no gaps within 8 pixels
  input  logic [11:0]            pix_rgb_i,
  output logic                   pix_ready_o,
  input  logic                   frame_i,      // the picture is complete

  input  logic                   shown_i,      // the display starts a new frame
  output logic [24:18]           show_o,       // the buffer that it should use from then on

  output pano_soc_pkg::mem_req_t mem_req_o,
  input  pano_soc_pkg::mem_rsp_t mem_rsp_i
);

  /////////////
  // Buffers //
  /////////////

  logic [1:0] draw_q, latest_q, show_q, show_d, free;

  assign show_d = shown_i ? latest_q : show_q;

  // The one that is neither shown nor just finished
  always_comb begin
    free = 2'd0;
    for (int unsigned i = 0; i < 3; i++) begin
      if (draw_q != 2'(i) && show_d != 2'(i)) free = 2'(i);
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      draw_q   <= 2'd0;
      latest_q <= 2'd1;
      show_q   <= 2'd1;
    end else begin
      show_q <= show_d;
      if (frame_i) begin
        latest_q <= draw_q;
        draw_q   <= free;
      end
    end
  end

  assign show_o = {base_i, show_q};

  ////////////
  // Pixels //
  ////////////

  // 8 pixels make one block of 16 bytes. The next ones are collected while a block is written.
  logic [6:0][11:0] shift_q;
  logic [7:0][11:0] block_q;
  logic [24:4]      addr_q;
  logic             full_q, asked_q, beat_q, last;

  assign last        = (pix_x_i[2:0] == 3'd7);
  assign pix_ready_o = ~(last & full_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shift_q <= '0;
      block_q <= '0;
      addr_q  <= '0;
      full_q  <= 1'b0;
      asked_q <= 1'b0;
      beat_q  <= 1'b0;
    end else begin
      if (pix_valid_i && pix_ready_o) begin
        shift_q <= {pix_rgb_i, shift_q[6:1]};
        if (last) begin
          block_q <= {pix_rgb_i, shift_q};
          addr_q  <= {base_i, draw_q, pix_y_i, pix_x_i[8:3]};
          full_q  <= 1'b1;
        end
      end
      if (mem_req_o.valid && mem_rsp_i.ready) asked_q <= 1'b1;
      if (mem_rsp_i.wready) begin
        beat_q <= ~beat_q;
        if (beat_q) begin
          full_q  <= 1'b0;
          asked_q <= 1'b0;
        end
      end
    end
  end

  always_comb begin
    mem_req_o       = '0;
    mem_req_o.valid = full_q & ~asked_q;
    mem_req_o.write = 1'b1;
    mem_req_o.addr  = {addr_q, 1'b0};
    mem_req_o.wstrb = '1;
    for (int unsigned i = 0; i < 4; i++) begin
      mem_req_o.wdata[16*i+:12] = beat_q ? block_q[i+4] : block_q[i];
    end
  end

  logic unused;
  assign unused = ^{mem_rsp_i.rvalid, mem_rsp_i.rdata};

endmodule
