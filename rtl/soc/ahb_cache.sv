// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Cache between an AHB-Lite port and the SDRAM, for instructions or data. Direct mapped, with lines of 32
// bytes.
//
// A hit has no wait states. After a miss, the line arrives with the wanted word first. The CPU goes on as
// soon as it has its word, and can use the rest of the line as it arrives, or other lines.
//
// Every write goes to the SDRAM, through a queue, and also changes the cache if the word is there. The CPU
// only waits if the queue is full. So the SDRAM is up to date when the queue is empty.
//
// Nothing here notices changes that others make to the SDRAM. The instruction cache must be emptied with
// fence.i after changing code. Both empty themselves after reset.

module ahb_cache #(
  parameter int unsigned  SizeBytes  = 8192,
  parameter bit           Writable   = 1'b0,   // 0 leaves out everything for writes
  parameter int unsigned  QueueDepth = 4,      // a power of two
  parameter bit           Snooping   = 1'b0,   // 1 drops lines that others change
  localparam int unsigned NumLines   = SizeBytes / 32,
  localparam int unsigned IndexWidth = $clog2(NumLines),
  localparam int unsigned TagWidth   = 25 - 5 - IndexWidth
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic                   hready_i,
  input  pano_soc_pkg::ahb_req_t req_i,
  output pano_soc_pkg::ahb_rsp_t rsp_o,

  input  logic                   flush_i,    // hold until flushed_o
  output logic                   flushed_o,
  output logic                   idle_o,     // no write is waiting here

  // Lines that others have changed. The SDRAM controller must have accepted the write already.
  input  logic                   snoop_valid_i,
  input  logic [24:5]            snoop_addr_i,
  output logic                   snoop_ready_o,

  output pano_soc_pkg::mem_req_t mem_req_o,
  input  pano_soc_pkg::mem_rsp_t mem_rsp_i
);

  /////////////////
  // Data phase  //
  /////////////////

  logic        busy_q;
  logic        write_q;
  logic [24:0] addr_q;
  logic [2:0]  size_q;
  logic        hit, done;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q  <= 1'b0;
      write_q <= 1'b0;
      size_q  <= '0;
      addr_q  <= '0;
    end else if (hready_i) begin
      busy_q  <= req_i.trans[1];
      write_q <= Writable & req_i.write;
      size_q  <= req_i.size;
      addr_q  <= req_i.addr[24:0];
    end
  end

  logic [3:0] strb;
  assign strb = pano_soc_pkg::size_to_strb(size_q, addr_q[1:0]);

  // Look up the next address, or the same one again if it has to wait.
  logic [24:3] look;
  assign look = (busy_q & ~done) ? addr_q[24:3] : req_i.addr[24:3];

  //////////
  // Fill //
  //////////

  logic        fill_q, fill_req_q;     // a line is on its way; it has not been requested yet
  logic [24:3] fill_addr_q;            // the first beat to arrive
  logic [1:0]  fill_cnt_q;
  logic [3:0]  fill_got_q;             // beats that are in the RAM
  logic [1:0]  fill_beat;
  logic        fill_start, fill_we, fill_last;

  // Beats arrive in this order: n, n ^ 1, n ^ 2, n ^ 3.
  assign fill_beat = fill_addr_q[4:3] ^ fill_cnt_q;
  assign fill_we   = fill_q & mem_rsp_i.rvalid;
  assign fill_last = fill_we & (fill_cnt_q == 2'd3);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fill_q      <= 1'b0;
      fill_req_q  <= 1'b0;
      fill_addr_q <= '0;
      fill_cnt_q  <= '0;
      fill_got_q  <= '0;
    end else if (fill_start) begin
      fill_q      <= 1'b1;
      fill_req_q  <= 1'b1;
      fill_addr_q <= addr_q[24:3];
      fill_cnt_q  <= '0;
      fill_got_q  <= '0;
    end else begin
      if (mem_rsp_i.ready) begin
        fill_req_q <= 1'b0;
      end
      if (fill_we) begin
        fill_cnt_q            <= fill_cnt_q + 2'd1;
        fill_got_q[fill_beat] <= 1'b1;
      end
      if (fill_last) begin
        fill_q <= 1'b0;
      end
    end
  end

  /////////////////
  // Write queue //
  /////////////////

  // An entry stays until the SDRAM controller has taken its data. The controller takes the data in the
  // order of the requests, but may accept the next request before that.
  localparam int unsigned PtrWidth = $clog2(QueueDepth);

  // Unpacked arrays, because synthesis makes a large shifter from an index into a packed one.
  logic [24:2]           queue_addr_q [QueueDepth];
  logic [31:0]           queue_data_q [QueueDepth];
  logic [3:0]            queue_strb_q [QueueDepth];
  logic [QueueDepth-1:0] valid_q, asked_q;               // in use; accepted by the controller
  logic [PtrWidth-1:0]   push_ptr_q, ask_ptr_q, pop_ptr_q;
  logic                  beat_q;                         // which half of the burst comes next
  logic                  push, pop, line_queued, ask;

  assign ask = valid_q[ask_ptr_q] & ~asked_q[ask_ptr_q];
  assign pop = mem_rsp_i.wready & beat_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      valid_q    <= '0;
      asked_q    <= '0;
      push_ptr_q <= '0;
      ask_ptr_q  <= '0;
      pop_ptr_q  <= '0;
      beat_q     <= 1'b0;
    end else if (Writable) begin
      if (push) begin
        valid_q[push_ptr_q] <= 1'b1;
        push_ptr_q          <= push_ptr_q + PtrWidth'(1);
      end
      if (ask && !fill_req_q && mem_rsp_i.ready) begin
        asked_q[ask_ptr_q] <= 1'b1;
        ask_ptr_q          <= ask_ptr_q + PtrWidth'(1);
      end
      if (mem_rsp_i.wready) begin
        beat_q <= ~beat_q;
      end
      if (pop) begin
        valid_q[pop_ptr_q] <= 1'b0;
        asked_q[pop_ptr_q] <= 1'b0;
        pop_ptr_q          <= pop_ptr_q + PtrWidth'(1);
      end
    end
  end

  always_ff @(posedge clk_i) begin
    if (Writable && push) begin
      queue_addr_q[push_ptr_q] <= addr_q[24:2];
      queue_data_q[push_ptr_q] <= req_i.wdata;
      queue_strb_q[push_ptr_q] <= strb;
    end
  end

  // A line cannot be read while a write to it is on its way.
  always_comb begin
    line_queued = 1'b0;
    for (int unsigned i = 0; i < QueueDepth; i++) begin
      line_queued |= valid_q[i] & (queue_addr_q[i][24:5] == addr_q[24:5]);
    end
  end

  assign idle_o = (valid_q == '0);

  // Reading a line goes first.
  always_comb begin
    mem_req_o = '{
      valid: fill_req_q | ask,
      write: ~fill_req_q,
      addr:  fill_req_q ? fill_addr_q : queue_addr_q[ask_ptr_q][24:3],
      len:   fill_req_q ? 3'd1 : 3'd0,
      wdata: {2{queue_data_q[pop_ptr_q]}},
      wstrb: '0
    };
    // Only the first beat holds the word.
    if (!beat_q) begin
      mem_req_o.wstrb = queue_addr_q[pop_ptr_q][2] ? {queue_strb_q[pop_ptr_q], 4'b0000} :
                                                     {4'b0000, queue_strb_q[pop_ptr_q]};
    end
  end

  ///////////
  // Flush //
  ///////////

  logic                  flushing_q, flushed_q;
  logic [IndexWidth-1:0] flush_cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      flushing_q  <= 1'b1;
      flush_cnt_q <= '0;
      flushed_q   <= 1'b0;
    end else if (flushing_q) begin
      flush_cnt_q <= flush_cnt_q + IndexWidth'(1);
      if (flush_cnt_q == '1) begin
        flushing_q <= 1'b0;
        flushed_q  <= flush_i;
      end
    end else if (!flush_i) begin
      flushed_q <= 1'b0;
    end else if (!flushed_q && !fill_q) begin
      flushing_q <= 1'b1;
    end
  end

  assign flushed_o = flushed_q;

  //////////
  // Tags //
  //////////

  logic                  tag_we;
  logic [IndexWidth-1:0] tag_waddr;
  logic [31:0]           tag_wdata, tag_rdata;
  logic                  drop_q;             // write a snooped line's tag now

  // A line loses its old contents when its fill starts, and is valid when the last beat arrives.
  always_comb begin
    tag_we    = flushing_q | fill_start | fill_last | drop_q;
    tag_waddr = fill_addr_q[5+:IndexWidth];
    tag_wdata = 32'({1'b1, fill_addr_q[24-:TagWidth]});
    if (flushing_q) begin
      tag_waddr = flush_cnt_q;
      tag_wdata = '0;
    end else if (fill_start) begin
      tag_waddr = addr_q[5+:IndexWidth];
      tag_wdata = '0;
    end else if (!fill_last) begin
      tag_waddr = snoop_addr_i[5+:IndexWidth];
      tag_wdata = '0;
    end
  end

  prim_ram_1r1w_2clk #(
    .Depth(NumLines)
  ) u_tags (
    .clk_w_i (clk_i),
    .w_en_i  (tag_we),
    .w_addr_i(tag_waddr),
    .w_data_i(tag_wdata),
    .clk_r_i (clk_i),
    .r_en_i  (1'b1),
    .r_addr_i(look[5+:IndexWidth]),
    .r_data_o(tag_rdata)
  );

  ///////////
  // Snoop //
  ///////////

  // A second copy of the tags, so that looking them up does not disturb the CPU. First the look-up, then
  // the comparison, then dropping the line if it is here. A line that is arriving may hold old data, so
  // that has to end first.
  if (Snooping) begin : gen_snoop
    logic        looked_q, look_now;
    logic [31:0] copy_rdata;

    assign look_now = snoop_valid_i & ~looked_q & ~drop_q & ~tag_we &
                      ~(fill_q & (fill_addr_q[24:5] == snoop_addr_i));

    prim_ram_1r1w_2clk #(
      .Depth(NumLines)
    ) u_tag_copy (
      .clk_w_i (clk_i),
      .w_en_i  (tag_we),
      .w_addr_i(tag_waddr),
      .w_data_i(tag_wdata),
      .clk_r_i (clk_i),
      .r_en_i  (1'b1),
      .r_addr_i(snoop_addr_i[5+:IndexWidth]),
      .r_data_o(copy_rdata)
    );

    logic match;
    assign match         = (copy_rdata[TagWidth:0] == {1'b1, snoop_addr_i[24-:TagWidth]});
    assign snoop_ready_o = (looked_q & ~match) | (drop_q & ~flushing_q & ~fill_start & ~fill_last);

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        looked_q <= 1'b0;
        drop_q   <= 1'b0;
      end else begin
        looked_q <= look_now;
        drop_q   <= (looked_q & match) | (drop_q & ~snoop_ready_o);
      end
    end

    logic unused_copy;
    assign unused_copy = ^copy_rdata[31:TagWidth+1];
  end else begin : gen_no_snoop
    assign drop_q        = 1'b0;
    assign snoop_ready_o = 1'b1;
    logic unused_snoop;
    assign unused_snoop = ^{snoop_valid_i, snoop_addr_i};
  end

  //////////
  // Data //
  //////////

  logic [1:0][31:0] data_rdata;
  logic [31:0]      word, merged;      // the word as it is, and with the write
  logic             store_we;          // a write to a word that is in the cache
  logic             bypass_q;          // the RAM was read while this word was written
  logic [31:0]      bypass_data_q;

  assign word = bypass_q ? bypass_data_q : data_rdata[addr_q[2]];

  always_comb begin
    merged = word;
    for (int unsigned i = 0; i < 4; i++) begin
      if (strb[i]) merged[8*i+:8] = req_i.wdata[8*i+:8];
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      bypass_q      <= 1'b0;
      bypass_data_q <= '0;
    end else if (Writable) begin
      bypass_q      <= store_we & (req_i.addr[24:2] == addr_q[24:2]);
      bypass_data_q <= merged;
    end
  end

  for (genvar i = 0; i < 2; i++) begin : gen_word
    prim_ram_1r1w_2clk #(
      .Depth(SizeBytes / 8)
    ) u_data (
      .clk_w_i (clk_i),
      .w_en_i  (fill_we | (store_we & (addr_q[2] == 1'(i)))),
      .w_addr_i(fill_we ? {fill_addr_q[5+:IndexWidth], fill_beat} : addr_q[3+:IndexWidth+2]),
      .w_data_i(fill_we ? mem_rsp_i.rdata[32*i+:32] : merged),
      .clk_r_i (clk_i),
      .r_en_i  (1'b1),
      .r_addr_i(look[3+:IndexWidth+2]),
      .r_data_o(data_rdata[i])
    );
  end

  /////////
  // Hit //
  /////////

  logic tag_hit, tag_ok_q;     // the tag is not from the clock in which it changed
  logic fill_hit_q;            // the word was already in the RAM, though its line is not complete
  logic arriving;              // the word is on its way in from the SDRAM right now

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tag_ok_q   <= 1'b0;
      fill_hit_q <= 1'b0;
    end else begin
      tag_ok_q   <= ~tag_we;
      fill_hit_q <= fill_q & (look[24:5] == fill_addr_q[24:5]) & fill_got_q[look[4:3]];
    end
  end

  assign tag_hit  = tag_ok_q & (tag_rdata[TagWidth:0] == {1'b1, addr_q[24-:TagWidth]});
  assign arriving = fill_we & (addr_q[24:5] == fill_addr_q[24:5]) & (addr_q[4:3] == fill_beat);
  assign hit      = tag_hit | fill_hit_q | arriving;

  assign fill_start = busy_q & ~write_q & ~hit & tag_ok_q & ~fill_q & ~flushing_q & ~line_queued;

  // A write waits for a free place in the queue, and while a line is written into the RAM. If the controller
  // ever left gaps in a line, a write to that same line would have to wait for all of it.
  assign push     = busy_q & write_q & tag_ok_q & ~valid_q[push_ptr_q] & ~fill_we &
                    ~(fill_q & (addr_q[24:5] == fill_addr_q[24:5]));
  assign store_we = push & tag_hit;
  assign done     = write_q ? push : hit;

  assign rsp_o.ready = ~busy_q | done;
  assign rsp_o.resp  = 1'b0;
  always_comb begin
    if (arriving) begin
      rsp_o.rdata = addr_q[2] ? mem_rsp_i.rdata[63:32] : mem_rsp_i.rdata[31:0];
    end else begin
      rsp_o.rdata = word;
    end
  end

  logic unused;
  assign unused = ^{req_i.addr[31:25], req_i.trans[0], req_i.write, tag_rdata[31:TagWidth+1]};

endmodule
