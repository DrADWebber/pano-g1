// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Shows a picture from the SDRAM: 640x480 pixels of one byte, which a palette turns into colours. It can
// also enlarge a smaller picture 2 or 4 times, and show pixels of 16 bits with 4 each of red, green and
// blue. Lines are then 1024 bytes apart, and may be missing at the top and bottom.
//
//   0x000 CTRL    0 on, 1 interrupt enable
//   0x004 BASE    address of the picture, a multiple of 128
//   0x008 STATUS  0 a frame has ended, 1 data came too late; write 1 to clear. 31:16 counts frames
//   0x00C MODE    1:0 enlarges by 1, 2 or 4; 2 pixels of 16 bits; 3 the picture comes from picture_i, not
//                 from BASE; 15:8 black lines at the top, and as many at the bottom. The other lines must be
//                 a multiple of the enlargement. At most 640 bytes for each line
//   0x400 PALETTE 256 words of 0x00RRGGBB, write only
//
// CTRL.0, BASE and MODE take effect at the end of a frame, so the picture never changes halfway. The buffer
// holds six lines, so the memory port needs no priority over the others.

module apb_disp #(
  parameter int unsigned NumBlocks = 4             // of 16 bytes in each burst: 1, 2, 4 or 8
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  // The colour follows the request by one clock. It is only valid while active_o is 1.
  input  pano_g1_pkg::vga_req_t  vga_req_i,
  output pano_g1_pkg::rgb_t      vga_rgb_o,
  output logic                   active_o,

  input  logic [24:7]            picture_i,        // of an emulated machine
  output logic                   frame_end_o,      // picture_i may change one clock later

  output pano_soc_pkg::mem_req_t mem_req_o,
  input  pano_soc_pkg::mem_rsp_t mem_rsp_i
);

  localparam int unsigned Depth      = 512;        // beats of 8 bytes
  localparam int unsigned PtrWidth   = $clog2(Depth) + 1;
  localparam int unsigned NumBeats   = 2 * NumBlocks;
  localparam int unsigned BurstBytes = 8 * NumBeats;
  localparam int unsigned BurstWidth = $clog2(640 / BurstBytes + 1);

  ///////////////
  // Registers //
  ///////////////

  logic        wr, wr_reg, wr_palette;
  logic        on_q, irq_en_q, ended_q, late_q;
  logic [24:7] base_q;
  logic [1:0]  scale_q;
  logic        rgb_q, follow_q;
  logic [7:0]  border_q;
  logic [15:0] frames_q;
  logic        frame_end, late;

  assign wr         = apb_i.psel & apb_i.penable & apb_i.pwrite;
  assign wr_reg     = wr & (apb_i.paddr[11:4] == '0);
  assign wr_palette = wr & (apb_i.paddr[11:10] == 2'b01) & (&apb_i.pstrb);

  // The first clock of the vertical blanking
  assign frame_end = (vga_req_i.y == 10'd480) & (vga_req_i.x == '0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      on_q     <= 1'b0;
      irq_en_q <= 1'b0;
      ended_q  <= 1'b0;
      late_q   <= 1'b0;
      base_q   <= '0;
      scale_q  <= '0;
      rgb_q    <= 1'b0;
      follow_q <= 1'b0;
      border_q <= '0;
      frames_q <= '0;
    end else begin
      if (wr_reg) begin
        unique case (apb_i.paddr[3:2])
          2'd0: {irq_en_q, on_q} <= apb_i.pwdata[1:0];
          2'd1: base_q <= apb_i.pwdata[24:7];
          2'd2: begin
            if (apb_i.pwdata[0]) ended_q <= 1'b0;
            if (apb_i.pwdata[1]) late_q <= 1'b0;
          end
          2'd3: begin
            {follow_q, rgb_q, scale_q} <= apb_i.pwdata[3:0];
            border_q                   <= apb_i.pwdata[15:8];
          end
          default: ;
        endcase
      end
      if (frame_end) begin
        ended_q  <= 1'b1;
        frames_q <= frames_q + 16'd1;
      end
      if (late) late_q <= 1'b1;
    end
  end

  assign frame_end_o   = frame_end;
  assign irq_o         = ended_q & irq_en_q;
  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;

  always_comb begin
    apb_o.prdata = '0;
    if (apb_i.paddr[11:4] == '0) begin
      unique case (apb_i.paddr[3:2])
        2'd0:    apb_o.prdata = 32'({irq_en_q, on_q});
        2'd1:    apb_o.prdata = 32'({base_q, 7'd0});
        2'd2:    apb_o.prdata = {frames_q, 14'd0, late_q, ended_q};
        2'd3:    apb_o.prdata = {16'd0, border_q, 4'd0, follow_q, rgb_q, scale_q};
        default: ;
      endcase
    end
  end

  /////////////
  // Reading //
  /////////////

  logic                  restart_q, active_q;
  logic [24:4]           block_q, line_q;         // to be asked for next, and its line
  logic [BurstWidth-1:0] bursts_q, line_bursts;    // of this line, still to be asked for
  logic [8:0]            lines_q;                  // still to be asked for
  logic [1:0]            repeat_q;                 // how often the monitor has had this line
  logic [PtrWidth-1:0]   asked_q, wptr_q, rptr_q, rptr, level;
  logic [PtrWidth-1:0]   ready_q;                  // wptr_q, when the buffer can be read
  logic [2:0]            byte_q;
  logic                  take, last_byte, waiting;

  // The mode of the current frame
  logic [1:0]            scale;                    // 0, 1 or 3: repeats of each pixel and line
  logic                  rgb, native;
  logic [7:0]            border;
  logic                  in_picture, next_pixel;

  assign native     = (scale == '0) & ~rgb;
  assign in_picture = ({1'b0, vga_req_i.y} >= 11'(border)) &
                      ({1'b0, vga_req_i.y} + 11'(border) < 11'd480);
  assign next_pixel = take & ((vga_req_i.x[1:0] & scale) == scale);

  // 640 bytes, or 320
  assign line_bursts = (scale == '0 || (scale == 2'd1 && rgb)) ? BurstWidth'(640 / BurstBytes)
                                                               : BurstWidth'(320 / BurstBytes);

  assign level     = asked_q - rptr_q;
  assign waiting   = (asked_q != wptr_q);          // for data that was asked for
  assign take      = vga_req_i.valid & active_q & in_picture;
  assign last_byte = next_pixel & (byte_q[2:1] == 2'd3) & (byte_q[0] | rgb);
  assign late      = take & (rptr_q == ready_q);
  assign active_o  = active_q;

  assign mem_req_o = '{
    valid:   (lines_q != '0) & (level <= PtrWidth'(Depth - NumBeats)),
    write:   1'b0,
    addr:    {block_q, 1'b0},
    len:     3'(NumBlocks - 1),
    default: '0
  };

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      restart_q <= 1'b0;
      active_q  <= 1'b0;
      block_q   <= '0;
      line_q    <= '0;
      bursts_q  <= '0;
      lines_q   <= '0;
      repeat_q  <= '0;
      scale     <= '0;
      rgb       <= 1'b0;
      border    <= '0;
      asked_q   <= '0;
      wptr_q    <= '0;
      ready_q   <= '0;
      rptr_q    <= '0;
      byte_q    <= '0;
    end else begin
      if (mem_req_o.valid && mem_rsp_i.ready) begin
        block_q  <= block_q + 21'(NumBlocks);
        bursts_q <= bursts_q - BurstWidth'(1);
        if (bursts_q == BurstWidth'(1)) begin
          bursts_q <= line_bursts;
          lines_q  <= lines_q - 9'd1;
          repeat_q <= repeat_q + 2'd1;
          block_q  <= line_q;
          if (repeat_q == scale) begin
            repeat_q <= '0;
            block_q  <= line_q + (native ? 21'(640 / 16) : 21'(1024 / 16));
            line_q   <= line_q + (native ? 21'(640 / 16) : 21'(1024 / 16));
          end
        end
        asked_q  <= asked_q + PtrWidth'(NumBeats);
      end
      if (mem_rsp_i.rvalid) wptr_q <= wptr_q + PtrWidth'(1);
      ready_q <= wptr_q;
      if (next_pixel) byte_q <= byte_q + (rgb ? 3'd2 : 3'd1);
      rptr_q <= rptr;

      // A frame that got no data in time can still have requests left. They are dropped, but not one that
      // the controller may be taking.
      if (frame_end) restart_q <= 1'b1;
      if (restart_q && !mem_req_o.valid && !waiting) begin
        restart_q <= 1'b0;
        active_q  <= on_q;
        block_q   <= {follow_q ? picture_i : base_q, 3'd0};
        line_q    <= {follow_q ? picture_i : base_q, 3'd0};
        lines_q   <= on_q ? (9'd480 - {border_q, 1'b0}) : '0;
        repeat_q  <= '0;
        scale     <= {scale_q[1], |scale_q};
        rgb       <= rgb_q;
        border    <= border_q;
        // The same as line_bursts, which still belongs to the last frame
        bursts_q  <= (scale_q == '0 || (scale_q == 2'd1 && rgb_q)) ? BurstWidth'(640 / BurstBytes)
                                                                   : BurstWidth'(320 / BurstBytes);
        asked_q   <= '0;
        wptr_q    <= '0;
        ready_q   <= '0;
        rptr_q    <= '0;
        byte_q    <= '0;
      end
    end
  end

  ////////////
  // Buffer //
  ////////////

  logic [63:0] beat;
  logic [7:0]  index;
  logic [31:0] colour;

  assign rptr = rptr_q + PtrWidth'(last_byte);

  for (genvar i = 0; i < 2; i++) begin : gen_buf
    prim_ram_1r1w_2clk #(
      .Depth(Depth)
    ) u_buf (
      .clk_w_i (clk_i),
      .w_en_i  (mem_rsp_i.rvalid),
      .w_addr_i(wptr_q[PtrWidth-2:0]),
      .w_data_i(mem_rsp_i.rdata[32*i+:32]),
      .clk_r_i (clk_i),
      .r_en_i  (1'b1),
      .r_addr_i(rptr[PtrWidth-2:0]),
      .r_data_o(beat[32*i+:32])
    );
  end

  assign index = 8'(beat >> {byte_q, 3'b000});

  // Colours without the palette take as long as those with it.
  logic [15:0] half;
  logic [11:0] half_q;
  logic        show_q;

  assign half = 16'(beat >> {byte_q[2:1], 4'b0000});

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      half_q <= '0;
      show_q <= 1'b0;
    end else begin
      half_q <= half[11:0];
      show_q <= take;
    end
  end

  prim_ram_1r1w_2clk #(
    .Depth(512)
  ) u_palette (
    .clk_w_i (clk_i),
    .w_en_i  (wr_palette),
    .w_addr_i({1'b0, apb_i.paddr[9:2]}),
    .w_data_i(apb_i.pwdata),
    .clk_r_i (clk_i),
    .r_en_i  (1'b1),
    .r_addr_i({1'b0, index}),
    .r_data_o(colour)
  );

  always_comb begin
    vga_rgb_o = '0;
    if (show_q) begin
      vga_rgb_o = rgb ? {{2{half_q[11:8]}}, {2{half_q[7:4]}}, {2{half_q[3:0]}}} : colour[23:0];
    end
  end

  logic unused_signals;
  assign unused_signals = ^{half[15:12], apb_i.paddr[31:12], apb_i.paddr[1:0], colour[31:24],
                            mem_rsp_i.wready, vga_req_i.frame_start};

endmodule
