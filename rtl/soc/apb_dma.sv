// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Copies or fills rectangles in the SDRAM, and moves frames between the SDRAM and the Ethernet buffers, at
// any byte alignment.
//
//   0x00 SRC     address of the first source byte, in the SDRAM or the Ethernet receive buffers
//   0x04 DST     address of the first destination byte, in the SDRAM or the Ethernet transmit buffer
//   0x08 SIZE    15:0 bytes per row, 31:16 rows; nothing happens if either is 0, except that done is set
//   0x0C STRIDE  15:0 from one source row to the next, 31:16 the same for the destination, both signed
//   0x10 FILL    32-bit pattern, which starts at word addresses
//   0x14 CTRL    write bit 0 to copy or bit 1 to fill; bit 2 enables the interrupt, bit 3 clears SUM first
//   0x18 STATUS  bit 0 busy, bit 1 done; write anything to clear done
//   0x1C SUM     sum of the little-endian 16-bit words moved from or to an Ethernet buffer
//
// A frame can go to the transmit buffer in several copies, if they are in order and leave no gaps.
//
// The registers ignore writes while the engine is busy, apart from STATUS.
//
// It starts when earlier writes from the CPU are in the SDRAM, and tells the data cache about each line
// it changes. Done means that the CPU sees all the new data. The instruction cache does not notice.
//
// Each row is copied in pieces of up to SegBytes: read all of a piece, then write it. So source and
// destination may overlap if the destination is lower, or if the rows are done from the last to the first
// with negative strides.

module apb_dma #(
  parameter int unsigned SegBytes  = 1024,
  parameter int unsigned MaxBlocks = 2       // of 16 bytes in one request: 1, 2, 4 or 8
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  input  logic                   cpu_idle_i,    // no write from the CPU is waiting
  output logic                   snoop_valid_o,
  output logic [24:5]            snoop_addr_o,
  input  logic                   snoop_ready_i,

  output logic                   eth_re_o,      // data comes one clock later
  output logic [11:2]            eth_raddr_o,
  input  logic [31:0]            eth_rdata_i,
  input  logic                   eth_rbusy_i,
  output logic                   eth_we_o,
  output logic [10:2]            eth_waddr_o,
  output logic [31:0]            eth_wdata_o,
  input  logic                   eth_wbusy_i,

  output pano_soc_pkg::mem_req_t mem_req_o,
  input  pano_soc_pkg::mem_rsp_t mem_rsp_i
);

  localparam int unsigned SegWidth  = $clog2(SegBytes);
  localparam int unsigned BufWords  = SegBytes / 8 + 2;
  // Counts beats of 8 bytes, with room to spare
  localparam int unsigned BeatWidth = SegWidth - 1;
  localparam int unsigned RamWidth  = $clog2(2 * SegBytes / 8);

  typedef enum logic [2:0] {
    StIdle,
    StSync,
    StSeg,
    StRead,
    StFlush,
    StWrite,
    StNext,
    StEnd
  } state_e;

  state_e      state_q;
  logic        fill_q, irq_en_q, done_q;
  logic [24:0] src_q, dst_q;                       // of this row
  logic [24:0] s_q, d_q;                           // of this piece
  logic [15:0] width_q, rows_q, left_q;
  logic [15:0] src_stride_q, dst_stride_q;
  logic [31:0] pattern_q;
  logic        wr, reg_sel;
  logic        rows_done_q;                        // the first row has started
  logic        src_eth_q, dst_eth_q;

  assign reg_sel = (apb_i.paddr[11:5] == '0);
  assign wr      = apb_i.psel & apb_i.penable & apb_i.pwrite & reg_sel & (state_q == StIdle);

  ////////////
  // Pieces //
  ////////////

  // A piece ends at a multiple of SegBytes in the destination.
  logic [SegWidth:0]   room, len, len_q;
  logic [24:0]         s_last, d_last;
  logic [20:0]         s_blocks, d_blocks;

  assign room     = (SegWidth+1)'(SegBytes) - {1'b0, d_q[SegWidth-1:0]};
  assign len      = (left_q > 16'(room)) ? room : left_q[SegWidth:0];
  assign s_last   = s_q + 25'(len) - 25'd1;
  assign d_last   = d_q + 25'(len) - 25'd1;
  assign s_blocks = s_last[24:4] - s_q[24:4] + 21'd1;
  assign d_blocks = d_last[24:4] - d_q[24:4] + 21'd1;

  //////////////
  // Requests //
  //////////////

  // Always the largest burst that is aligned to its own size, so that the beats come in order
  logic [24:4]          block_q;
  logic [BeatWidth-1:0] blocks_q;
  logic [3:0]           burst;
  logic                 want, taken;

  always_comb begin
    burst = 4'd1;
    for (int unsigned i = 2; i <= MaxBlocks; i = 2 * i) begin
      if (blocks_q >= BeatWidth'(i) && (block_q[6:4] & 3'(i - 1)) == '0) burst = 4'(i);
    end
  end

  assign want  = (state_q == StRead || (state_q == StWrite && !snoop_valid_o)) & (blocks_q != '0);
  assign taken = want & mem_rsp_i.ready;

  //////////////////////
  // Source alignment //
  //////////////////////

  logic                 skip_q;                    // the first beat is not needed
  logic                 lead_q;                    // the first beat only goes into prev_q
  logic [2:0]           rot_q;
  logic [63:0]          prev_q, aligned;
  logic [127:0]         both;
  logic                 beat_in, buf_we;
  logic [BeatWidth-1:0] beats_q;                   // still to come
  logic [RamWidth-1:0]  wptr_q, rptr_q, rptr;
  logic [63:0]          buf_rdata;
  logic [11:0]          s_last_q;

  // The receive buffers are 32 bits wide, so a beat takes two reads.
  logic [11:2]          eth_word_q, eth_got_q;
  logic [BeatWidth:0]   eth_left_q;
  logic                 eth_valid_q;
  logic [31:0]          eth_low_q;
  logic [63:0]          beat;

  assign eth_re_o    = (state_q == StRead) & src_eth_q & (eth_left_q != '0) & ~eth_rbusy_i;
  assign eth_raddr_o = eth_word_q;

  assign beat_in = (state_q == StRead) &
                   (src_eth_q ? (eth_valid_q & eth_got_q[2]) : mem_rsp_i.rvalid);
  assign beat    = src_eth_q ? {eth_rdata_i, eth_low_q} : mem_rsp_i.rdata;
  assign both    = {beat, prev_q};
  assign aligned = 64'(both >> {rot_q, 3'b000});
  assign buf_we  = (beat_in & ~skip_q & ~lead_q) | (state_q == StFlush);

  for (genvar i = 0; i < 2; i++) begin : gen_buf
    prim_ram_1r1w_2clk #(
      .Depth(2 ** RamWidth)
    ) u_buf (
      .clk_w_i (clk_i),
      .w_en_i  (buf_we),
      .w_addr_i(wptr_q),
      .w_data_i(aligned[32*i+:32]),
      .clk_r_i (clk_i),
      .r_en_i  (1'b1),
      .r_addr_i(rptr),
      .r_data_o(buf_rdata[32*i+:32])
    );
  end

  ////////////
  // Writes //
  ////////////

  logic                 pad_q;                     // the first beat is before the first byte
  logic [BeatWidth-1:0] words_q;                   // beats still to write, without the padding
  logic                 first_q;
  logic [7:0]           first_strb_q, last_strb_q, strb;

  // The transmit buffer is 32 bits wide, and takes only whole words. The start of a word that the last copy
  // ended in comes from hold_q.
  logic        primed_q, half_q, eth_next, next;
  logic [3:0]  eth_strb;
  logic [31:0] eth_new, hold_q;

  assign eth_next    = (state_q == StWrite) & dst_eth_q & primed_q & (words_q != '0) & ~eth_wbusy_i;
  assign next        = dst_eth_q ? (eth_next & half_q) : mem_rsp_i.wready;
  assign eth_strb    = half_q ? strb[7:4] : strb[3:0];
  assign eth_new     = half_q ? mem_req_o.wdata[63:32] : mem_req_o.wdata[31:0];
  assign eth_we_o    = eth_next & (eth_strb != '0);
  assign eth_waddr_o = {d_q[10:3] + 8'(rptr_q), half_q};

  always_comb begin
    for (int unsigned i = 0; i < 4; i++) begin
      eth_wdata_o[8*i+:8] = eth_strb[i] ? eth_new[8*i+:8] : hold_q[8*i+:8];
    end
  end

  assign rptr = (state_q != StWrite) ? '0 : (next && !pad_q) ? rptr_q + RamWidth'(1) : rptr_q;

  //////////////
  // Checksum //
  //////////////

  logic [31:0] sum_q, sum_word;
  logic        sum_en;

  always_comb begin
    sum_en   = eth_we_o;
    sum_word = '0;
    for (int unsigned i = 0; i < 4; i++) begin
      if (state_q == StWrite) begin
        if (eth_strb[i]) sum_word[8*i+:8] = eth_new[8*i+:8];
      end else if ({eth_got_q, 2'(i)} >= s_q[11:0] && {eth_got_q, 2'(i)} <= s_last_q) begin
        sum_word[8*i+:8] = eth_rdata_i[8*i+:8];
      end
    end
    if (state_q == StRead) sum_en = eth_valid_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      sum_q       <= '0;
      hold_q      <= '0;
      half_q      <= 1'b0;
      primed_q    <= 1'b0;
      eth_word_q  <= '0;
      eth_got_q   <= '0;
      eth_left_q  <= '0;
      eth_valid_q <= 1'b0;
      eth_low_q   <= '0;
      s_last_q    <= '0;
    end else begin
      if (wr && apb_i.paddr[4:2] == 3'd5 && apb_i.pwdata[3]) begin
        sum_q <= '0;
      end else if (sum_en) begin
        sum_q <= sum_q + 32'(sum_word[15:0]) + 32'(sum_word[31:16]);
      end
      if (eth_we_o) hold_q <= eth_wdata_o;
      primed_q    <= (state_q == StWrite);
      half_q      <= (state_q == StWrite) & (half_q ^ eth_next);
      eth_valid_q <= eth_re_o;
      if (state_q == StSeg) begin
        s_last_q   <= s_last[11:0];
        eth_word_q <= {s_q[11:4], 2'b00};
        eth_left_q <= (BeatWidth+1)'({s_blocks, 2'b00});
      end else if (eth_re_o) begin
        eth_word_q <= eth_word_q + 10'd1;
        eth_left_q <= eth_left_q - (BeatWidth+1)'(1);
        eth_got_q  <= eth_word_q;
      end
      if (eth_valid_q) eth_low_q <= eth_rdata_i;
    end
  end

  always_comb begin
    strb = '1;
    if (first_q) strb &= first_strb_q;
    if (words_q == BeatWidth'(1)) strb &= last_strb_q;
    if (pad_q || words_q == '0) strb = '0;
  end

  assign mem_req_o = '{
    valid: want,
    write: (state_q == StWrite),
    addr:  {block_q, 1'b0},
    len:   3'(burst - 4'd1),
    wdata: fill_q ? {2{pattern_q}} : buf_rdata,
    wstrb: strb
  };

  // The data of a burst can still be on its way when the last request has been taken.
  logic [BeatWidth-1:0] wbeats_q;                  // still to be taken

  ///////////
  // Snoop //
  ///////////

  logic [24:5] snoop_q;
  logic [2:0]  snoops_q;

  assign snoop_valid_o = (snoops_q != '0);
  assign snoop_addr_o  = snoop_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      snoop_q  <= '0;
      snoops_q <= '0;
    end else if (taken && state_q == StWrite) begin
      snoop_q  <= block_q[24:5];
      snoops_q <= (burst == 4'd1) ? 3'd1 : 3'(burst >> 1);
    end else if (snoop_valid_o && snoop_ready_i) begin
      snoop_q  <= snoop_q + 20'd1;
      snoops_q <= snoops_q - 3'd1;
    end
  end

  /////////////
  // Control //
  /////////////

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= StIdle;
      rows_done_q  <= 1'b0;
      fill_q       <= 1'b0;
      irq_en_q     <= 1'b0;
      done_q       <= 1'b0;
      src_eth_q    <= 1'b0;
      dst_eth_q    <= 1'b0;
      src_q        <= '0;
      dst_q        <= '0;
      s_q          <= '0;
      d_q          <= '0;
      width_q      <= '0;
      rows_q       <= '0;
      left_q       <= '0;
      src_stride_q <= '0;
      dst_stride_q <= '0;
      pattern_q    <= '0;
      len_q        <= '0;
      block_q      <= '0;
      blocks_q     <= '0;
      skip_q       <= 1'b0;
      lead_q       <= 1'b0;
      rot_q        <= '0;
      prev_q       <= '0;
      beats_q      <= '0;
      wptr_q       <= '0;
      rptr_q       <= '0;
      pad_q        <= 1'b0;
      first_q      <= 1'b0;
      first_strb_q <= '0;
      last_strb_q  <= '0;
      words_q      <= '0;
      wbeats_q     <= '0;
    end else begin
      if (wr) begin
        unique case (apb_i.paddr[4:2])
          3'd0: {src_eth_q, src_q} <= {~apb_i.pwdata[31], apb_i.pwdata[24:0]};
          3'd1: {dst_eth_q, dst_q} <= {~apb_i.pwdata[31], apb_i.pwdata[24:0]};
          3'd2: {rows_q, width_q} <= apb_i.pwdata;
          3'd3: {dst_stride_q, src_stride_q} <= apb_i.pwdata;
          3'd4: pattern_q <= apb_i.pwdata;
          3'd5: begin
            irq_en_q <= apb_i.pwdata[2];
            fill_q   <= apb_i.pwdata[1];
          end
          default: ;
        endcase
      end
      if (apb_i.psel && apb_i.penable && apb_i.pwrite && reg_sel && apb_i.paddr[4:2] == 3'd6) begin
        done_q <= 1'b0;
      end

      if (taken) begin
        block_q  <= block_q + 21'(burst);
        blocks_q <= blocks_q - BeatWidth'(burst);
      end

      unique case (state_q)
        StIdle: begin
          if (wr && apb_i.paddr[4:2] == 3'd5 && apb_i.pwdata[1:0] != '0) begin
            if (rows_q == '0 || width_q == '0) begin
              done_q <= 1'b1;
            end else begin
              state_q <= StSync;
            end
          end
          rows_done_q <= 1'b0;
        end
        StSync: begin
          s_q    <= src_q;
          d_q    <= dst_q;
          left_q <= width_q;
          if (cpu_idle_i || rows_done_q) begin
            state_q <= StSeg;
          end
        end
        StSeg: begin
          len_q        <= len;
          skip_q       <= s_q[3];
          lead_q       <= (s_q[2:0] >= d_q[2:0]);
          rot_q        <= s_q[2:0] - d_q[2:0];
          beats_q      <= BeatWidth'({s_blocks, 1'b0});
          wptr_q       <= '0;
          pad_q        <= d_q[3] & ~dst_eth_q;
          first_q      <= 1'b1;
          first_strb_q <= 8'hFF << d_q[2:0];
          last_strb_q  <= 8'hFF >> (3'd7 - d_last[2:0]);
          words_q      <= BeatWidth'(d_last[24:3] - d_q[24:3]) + BeatWidth'(1);
          wbeats_q     <= BeatWidth'({d_blocks, 1'b0});
          block_q      <= fill_q ? d_q[24:4] : s_q[24:4];
          blocks_q     <= fill_q ? BeatWidth'(d_blocks) : BeatWidth'(s_blocks);
          if (fill_q ? dst_eth_q : src_eth_q) begin
            blocks_q <= '0;
          end
          state_q      <= fill_q ? StWrite : StRead;
        end
        StRead: begin
          if (beat_in) begin
            beats_q <= beats_q - BeatWidth'(1);
            skip_q  <= 1'b0;
            if (!skip_q) begin
              prev_q <= beat;
              lead_q <= 1'b0;
            end
            if (buf_we) begin
              wptr_q <= wptr_q + RamWidth'(1);
            end
            if (beats_q == BeatWidth'(1)) begin
              state_q <= StFlush;
            end
          end
        end
        // The last bytes can be in prev_q.
        StFlush: begin
          block_q  <= d_q[24:4];
          blocks_q <= dst_eth_q ? '0 : wbeats_q >> 1;
          state_q  <= StWrite;
        end
        StWrite: begin
          if (next) begin
            wbeats_q <= wbeats_q - BeatWidth'(1);
            pad_q    <= 1'b0;
            if (!pad_q) begin
              first_q <= 1'b0;
              words_q <= (words_q == '0) ? '0 : words_q - BeatWidth'(1);
            end
          end
          if (dst_eth_q ? (words_q == '0) :
              (blocks_q == '0 && !snoop_valid_o && wbeats_q == BeatWidth'(mem_rsp_i.wready))) begin
            state_q <= StNext;
          end
        end
        StNext: begin
          left_q  <= left_q - 16'(len_q);
          s_q     <= s_q + 25'(len_q);
          d_q     <= d_q + 25'(len_q);
          state_q <= StSeg;
          if (left_q == 16'(len_q)) begin
            state_q <= StEnd;
          end
        end
        StEnd: begin
          rows_q  <= rows_q - 16'd1;
          src_q   <= src_q + {{9{src_stride_q[15]}}, src_stride_q};
          dst_q   <= dst_q + {{9{dst_stride_q[15]}}, dst_stride_q};
          rows_done_q <= 1'b1;
          state_q     <= StSync;
          if (rows_q == 16'd1) begin
            state_q <= StIdle;
            done_q  <= 1'b1;
          end
        end
        default: state_q <= StIdle;
      endcase
      rptr_q <= rptr;
    end
  end

  ///////////////
  // Registers //
  ///////////////

  assign irq_o         = done_q & irq_en_q;
  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;
  always_comb begin
    apb_o.prdata = '0;
    if (reg_sel && apb_i.paddr[4:2] == 3'd6) apb_o.prdata = 32'({done_q, state_q != StIdle});
    if (reg_sel && apb_i.paddr[4:2] == 3'd7) apb_o.prdata = sum_q;
  end

  initial begin
    assert (2 ** RamWidth >= BufWords);
  end

  logic unused;
  assign unused = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pstrb, s_last[3:0]};

endmodule
