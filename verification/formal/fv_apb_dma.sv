// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// One arbitrary copy or fill, with any addresses, up to two rows, any strides, and any timing of the SDRAM and
// the Ethernet buffers. The proof follows one arbitrary byte of the destination, which stands for all of them:
// when the engine says that it is done, a byte inside the rows has the right value, and one outside them was not
// touched. It also covers the check sum and the notices to the data cache. The pieces are shorter than ours.
//
// The engine moves data but decides nothing by it. So one bit of the byte is enough, and all other data can be 0:
// if a wrong bit could arrive, it would also do so when the right one is 1.
//
// Any copy with any timing is too much for the engines. So there are two kinds of proof: any copy while nothing
// waits, where Ended_A shows that the clocks are enough for the longest one, and some awkward copies with any timing.

module fv_apb_dma #(
  parameter int unsigned SegBytes = 16,
  parameter int unsigned Kind     = 0,     // 0: fill, 1: SDRAM to SDRAM, 2: from Ethernet, 3: to Ethernet
  parameter int unsigned Bit      = 0,     // the bit of the byte to follow
  parameter bit          Sum      = 1'b0,  // check the sum, instead of the bytes
  parameter bit          Ready    = 1'b0,  // nothing ever waits
  parameter int unsigned Last     = 76,    // then every copy has ended
  parameter int unsigned Src      = 0,     // if Width is not 0, only this copy: addresses, width and strides
  parameter int unsigned Dst      = 0,
  parameter int unsigned Width    = 0,
  parameter int          Stride   = 0
) (
  input logic        clk_i,
  input logic [6:0]  src_i, dst_i,
  input logic [4:0]  width_i,
  input logic        two_rows_i,
  input logic [5:0]  src_stride_i, dst_stride_i,
  input logic [31:0] pattern_i,
  input logic [7:0]  followed_i,           // the byte's address in the destination
  input logic [7:0]  value_i,              // of the byte in the source that belongs there
  input logic        idle_i, snoop_ready_i, rbusy_i, wbusy_i, mem_ready_i, mem_read_i, mem_write_i
);

  always_comb begin
    if (Ready) begin
      assume (idle_i && snoop_ready_i && !rbusy_i && !wbusy_i && mem_ready_i && mem_read_i && mem_write_i);
    end
    if (Width != 0) begin
      assume (src_i == 7'(Src) && dst_i == 7'(Dst) && width_i == 5'(Width) && two_rows_i);
      assume (src_stride_i == 6'(Stride) && dst_stride_i == 6'(Stride));
    end
  end

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  // The arguments stay the same during a proof.
  logic               two_rows;
  logic [24:0]        src, dst, followed;
  logic [15:0]        width;
  logic signed [15:0] src_stride, dst_stride;
  logic [31:0]        pattern;
  logic [7:0]         value;

  localparam bit fill    = (Kind == 0);
  localparam bit src_eth = (Kind == 2);
  localparam bit dst_eth = (Kind == 3);

  always @(posedge clk_i) begin
    if (!rst_n) begin
      two_rows   <= two_rows_i && !dst_eth;  // several copies to the transmit buffer must have no gaps
      src        <= 25'h200 + 25'(src_i);
      dst        <= 25'h200 + 25'(dst_i);
      followed   <= 25'h1C0 + 25'(followed_i);
      width      <= 16'(width_i);
      src_stride <= 16'($signed(src_stride_i));
      dst_stride <= 16'($signed(dst_stride_i));
      pattern    <= pattern_i;
      value      <= value_i;
    end
  end

  // The last row that has the byte decides about its value.
  logic [24:0] offset [2];
  logic        inside_row [2];
  logic        covered;
  logic [24:0] origin;
  logic [7:0]  expected;

  assign offset[0]     = followed - dst;
  assign offset[1]     = followed - (dst + 25'(dst_stride));
  assign inside_row[0] = (offset[0] < 25'(width));
  assign inside_row[1] = two_rows && (offset[1] < 25'(width));
  assign covered        = inside_row[0] || inside_row[1];
  assign origin        = inside_row[1] ? src + 25'(src_stride) + offset[1] : src + offset[0];
  assign expected      = fill ? pattern[8*followed[1:0]+:8] : value;

  ///////////////////
  // The registers //
  ///////////////////

  logic [2:0]             step;
  pano_soc_pkg::apb_req_t apb;
  pano_soc_pkg::apb_rsp_t apb_rsp;

  always @(posedge clk_i) begin
    if (!rst_n) step <= 3'd0;
    else if (step != 3'd6) step <= step + 3'd1;
  end

  always_comb begin
    apb         = '0;
    apb.psel    = rst_n;
    apb.penable = 1'b1;
    apb.pwrite  = (step < 3'd6);
    apb.pstrb   = '1;
    apb.paddr   = 32'(step) << 2;
    unique case (step)
      3'd0: apb.pwdata = {~src_eth, 6'd0, src};
      3'd1: apb.pwdata = {~dst_eth, 6'd0, dst};
      3'd2: apb.pwdata = {14'd0, two_rows, ~two_rows, width};
      3'd3: apb.pwdata = {dst_stride, src_stride};
      3'd4: apb.pwdata = pattern;
      3'd5: apb.pwdata = {28'd0, 2'b11, fill, ~fill};
      default: apb.paddr = 32'h1C;       // the sum
    endcase
  end

  logic                   done, snoop_valid, eth_re, eth_we;
  logic [24:5]            snoop_addr;
  logic [11:2]            eth_raddr;
  logic [10:2]            eth_waddr;
  logic [31:0]            eth_rdata, eth_wdata;
  pano_soc_pkg::mem_req_t mem_req;
  pano_soc_pkg::mem_rsp_t mem_rsp;

  apb_dma #(
    .SegBytes(SegBytes)
  ) dut (
    .clk_i,
    .rst_ni       (rst_n),
    .apb_i        (apb),
    .apb_o        (apb_rsp),
    .irq_o        (done),
    .cpu_idle_i   (idle_i),
    .snoop_valid_o(snoop_valid),
    .snoop_addr_o (snoop_addr),
    .snoop_ready_i,
    .eth_re_o     (eth_re),
    .eth_raddr_o  (eth_raddr),
    .eth_rdata_i  (eth_rdata),
    .eth_rbusy_i  (rbusy_i),
    .eth_we_o     (eth_we),
    .eth_waddr_o  (eth_waddr),
    .eth_wdata_o  (eth_wdata),
    .eth_wbusy_i  (wbusy_i),
    .mem_req_o    (mem_req),
    .mem_rsp_i    (mem_rsp)
  );

  ///////////////////////////
  // The source, unchanged //
  ///////////////////////////

  // Up to two requests that have been accepted, but whose data has not all moved
  logic [1:0]       count;
  logic             writing;
  logic [1:0][24:3] beat_addr;
  logic [1:0][2:0]  beats;                 // still to move, without one
  logic             accept, move;

  assign accept = mem_req.valid & mem_rsp.ready;
  assign move   = mem_rsp.rvalid | mem_rsp.wready;

  always_comb begin
    mem_rsp        = '0;
    // The controller finishes one direction before it starts the other.
    mem_rsp.ready  = mem_ready_i & mem_req.valid & (count != 2'd2) & (count == 2'd0 || writing == mem_req.write);
    mem_rsp.rvalid = (count != 2'd0) & ~writing & mem_read_i;
    mem_rsp.wready = (count != 2'd0) & writing & mem_write_i;
    if (beat_addr[0] == origin[24:3]) mem_rsp.rdata[8*origin[2:0]+:8] = value;
  end

  logic [1:0][24:3] beat_addr_after;
  logic [1:0][2:0]  beats_after;
  logic [1:0]       count_after;

  always_comb begin
    beat_addr_after = beat_addr;
    beats_after     = beats;
    count_after     = count;
    if (move) begin
      beat_addr_after[0] = beat_addr[0] + 22'd1;
      beats_after[0]     = beats[0] - 3'd1;
      if (beats[0] == 3'd0) begin
        beat_addr_after[0] = beat_addr[1];
        beats_after[0]     = beats[1];
        count_after        = count - 2'd1;
      end
    end
    if (accept) begin
      beat_addr_after[count_after[0]] = mem_req.addr;
      beats_after[count_after[0]]     = {mem_req.len[1:0], 1'b1};
      count_after                     = count_after + 2'd1;
    end
  end

  logic eth_hit;

  always_comb begin
    eth_rdata = '0;
    if (eth_hit) eth_rdata[8*origin[1:0]+:8] = value;
  end

  /////////////////////
  // The destination //
  /////////////////////

  logic       touched, told;
  logic [7:0] got;
  logic       store, eth_store;

  assign store     = mem_rsp.wready & (beat_addr[0] == followed[24:3]) & mem_req.wstrb[followed[2:0]] & ~dst_eth;
  assign eth_store = eth_we & (eth_waddr == followed[10:2]) & dst_eth;

  always @(posedge clk_i) begin
    if (!rst_n) begin
      count   <= 2'd0;
      touched <= 1'b0;
      told    <= 1'b0;
    end else begin
      count     <= count_after;
      beat_addr <= beat_addr_after;
      beats     <= beats_after;
      if (accept) writing <= mem_req.write;
      eth_hit <= eth_re & (eth_raddr == origin[11:2]);
      if (store) begin
        touched <= 1'b1;
        got     <= mem_req.wdata[8*followed[2:0]+:8];
      end
      if (eth_store) begin
        touched <= 1'b1;
        got     <= eth_wdata[8*followed[1:0]+:8];
      end
      // The cache must hear of a line after the write has been accepted.
      if (snoop_valid && snoop_ready_i && snoop_addr == followed[24:5]) told <= 1'b1;
      if (accept && mem_req.write && mem_req.addr[24:5] == followed[24:5]) told <= 1'b0;
    end
  end

  // Only bytes that move from or to an Ethernet buffer count, by their place there.
  logic [31:0] sum;
  assign sum = (src_eth ? origin[0] : followed[0]) ? {16'd0, value, 8'd0} : {24'd0, value};

  // The longest copy is over before the proof ends.
  logic [6:0] clocks;
  logic       ended;

  always @(posedge clk_i) begin
    if (!rst_n) begin
      clocks <= 7'd0;
      ended  <= 1'b0;
    end else begin
      clocks <= clocks + 7'd1;
      if (done) ended <= 1'b1;
      if (Ready && clocks == 7'(Last)) Ended_A: assert (ended);
    end
  end

  always @(posedge clk_i) begin
    if (rst_n) begin
      // The SDRAM gets only what it can do.
      if (mem_req.valid) begin
        Size_A:  assert (mem_req.len inside {3'd0, 3'd1});
        Align_A: assert (mem_req.addr[3] == 1'b0 && (mem_req.len == 3'd0 || mem_req.addr[4] == 1'b0));
        Side_A:  assert (mem_req.write ? !dst_eth : !src_eth && !fill);
      end
      if (eth_we) EthSide_A: assert (dst_eth);
      if (done) begin
        Finished_A: assert (count == 2'd0);
        if (covered && !Sum) begin
          Written_A: assert (touched);
          Value_A:   assert (got[Bit] == expected[Bit]);
          if (!dst_eth) Told_A: assert (told);
        end else if (!dst_eth && !Sum) begin
          Outside_A: assert (!touched);
        end
        if (Sum && covered && !two_rows) Sum_A: assert (apb_rsp.prdata == sum);
        if (dst_eth) ToEth_C: cover (covered && width == 16'd19 && dst[2:0] == 3'd5);
        else         Rows_C:  cover (covered && two_rows && width == 16'd19 && src[1:0] == 2'd3);
        Outside_C: cover (!covered && width != 16'd0);
      end
    end
  end

endmodule
