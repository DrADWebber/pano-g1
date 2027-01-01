// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The CPU always reads what was last written, whatever the timing of the bus, the SDRAM and other writers. The
// proof follows one bit of a word at an arbitrary address, which stands for all of them, because the bits of a
// word only meet in the byte strobes. It includes the memory behind the cache as far as that bit is concerned.
// The cache is smaller than ours, and so is the memory: 8 lines for each line of the cache.

module fv_ahb_cache #(
  parameter int unsigned SizeBytes = 64,
  parameter int unsigned MemBits   = 9,         // of the byte address
  parameter bit          Data      = 1'b1,      // 1 for the data cache, 0 for the instruction cache
  parameter int unsigned Bit       = 0          // the bit to follow
) (
  input logic                   clk_i,
  input logic                   mine_i,        // the address phase is for the cache
  input logic                   other_ready_i,
  input pano_soc_pkg::ahb_req_t req_i,
  input logic                   mem_ready_i, mem_write_i, mem_read_i,
  input logic [63:0]            mem_rdata_i,   // contents that are not followed
  input logic                   ext_i,         // somebody else writes the followed word
  input logic                   ext_data_i,
  input logic                   notice_i,      // tell the cache about a change, or empty it
  input logic [24:5]            notice_line_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::ahb_req_t req;
  pano_soc_pkg::ahb_rsp_t rsp;
  pano_soc_pkg::mem_req_t mem_req;
  pano_soc_pkg::mem_rsp_t mem_rsp;
  logic                   hready, flushed, idle, snoop_ready;
  logic                   notice_q;
  logic [24:5]            line_q;

  always_comb begin
    req = req_i;
    if (!mine_i) req.trans = pano_soc_pkg::HtransIdle;
    if (!Data) req.write = 1'b0;
    req.addr[24:MemBits] = '0;
  end

  ahb_cache #(
    .SizeBytes(SizeBytes),
    .Writable (Data),
    .Snooping (Data)
  ) dut (
    .clk_i,
    .rst_ni       (rst_n),
    .hready_i     (hready),
    .req_i        (req),
    .rsp_o        (rsp),
    .flush_i      (~Data & notice_q),
    .flushed_o    (flushed),
    .idle_o       (idle),
    .snoop_valid_i(Data & notice_q),
    .snoop_addr_i (line_q),
    .snoop_ready_o(snoop_ready),
    .mem_req_o    (mem_req),
    .mem_rsp_i    (mem_rsp)
  );

  /////////////
  // The CPU //
  /////////////

  logic [24:2] followed;
  logic        owner, write, stalled, hit;
  logic [24:0] addr;
  logic [2:0]  size;
  logic        wdata_q;

  assign hready = owner ? rsp.ready : other_ready_i;
  assign hit    = owner & (addr[24:2] == followed);

  always @(posedge clk_i) begin
    followed <= followed & 23'((1 << (MemBits - 2)) - 1);
    wdata_q  <= req_i.wdata[Bit];
    stalled  <= rst_n & ~hready;
    if (!rst_n) begin
      owner <= 1'b0;
    end else if (hready) begin
      owner <= req.trans[1];
      write <= req.write;
      addr  <= req.addr[24:0];
      size  <= req.size;
    end
  end

  ////////////////
  // The memory //
  ////////////////

  logic        stored, want, old;     // in the memory; as the CPU must see it; before somebody else's write
  logic        window;                // the cache does not know of that write yet

  // Writes that the memory has accepted, but whose data it has not taken: up to three
  logic [2:0]  w_hit;                 // for the followed block of 16 bytes
  logic [2:0]  w_half;                // its first beat
  logic [1:0]  w_count;
  logic        w_beat;
  logic        w_take, w_accept;

  assign w_accept = mem_req.valid & mem_req.write & mem_rsp.ready;
  assign w_take   = (w_count != 2'd0) & (mem_write_i | w_beat);

  // A read, whose data is fixed when it is accepted
  logic        r_busy, r_accept, r_give;
  logic [1:0]  r_count;
  logic [24:3] r_addr;
  logic        r_data;

  assign r_accept = mem_req.valid & ~mem_req.write & mem_rsp.ready;
  assign r_give   = r_busy & (mem_read_i | (r_count != 2'd0));   // no gaps

  logic [24:3] r_beat;
  assign r_beat = {r_addr[24:5], r_addr[4:3] ^ r_count};

  always_comb begin
    mem_rsp        = '0;
    mem_rsp.ready  = mem_ready_i & mem_req.valid & (w_count != 2'd3);
    mem_rsp.wready = w_take;
    mem_rsp.rvalid = r_give;
    mem_rsp.rdata  = mem_rdata_i;
    if (r_beat == followed[24:3]) begin
      if (followed[2]) mem_rsp.rdata[32+Bit] = r_data;
      else             mem_rsp.rdata[Bit]    = r_data;
    end
  end

  logic [2:0] w_hit_after, w_half_after;
  logic [1:0] w_count_after;
  logic       store;
  logic       w_strb, w_data;

  always_comb begin
    w_hit_after   = w_hit;
    w_half_after  = w_half;
    w_count_after = w_count;
    if (w_take && w_beat) begin
      w_hit_after   = w_hit >> 1;
      w_half_after  = w_half >> 1;
      w_count_after = w_count - 2'd1;
    end
    if (w_accept) begin
      w_hit_after[w_count_after]  = (mem_req.addr[24:4] == followed[24:4]);
      w_half_after[w_count_after] = mem_req.addr[3];
      w_count_after               = w_count_after + 2'd1;
    end
  end

  assign store  = w_take & w_hit[0] & ((w_half[0] ^ w_beat) == followed[3]);
  assign w_strb = followed[2] ? mem_req.wstrb[4+Bit/8] : mem_req.wstrb[Bit/8];
  assign w_data = followed[2] ? mem_req.wdata[32+Bit] : mem_req.wdata[Bit];

  logic [3:0] lanes;
  assign lanes = pano_soc_pkg::size_to_strb(size, addr[1:0]);

  // Somebody else only writes a word that the CPU is not writing, too.
  logic ext, told;
  assign ext  = ext_i & ~window & (stored == want) & idle & ~notice_q;
  assign told = notice_q & (Data ? snoop_ready : flushed);

  always @(posedge clk_i) begin
    if (!rst_n) begin
      want     <= stored;
      window   <= 1'b0;
      notice_q <= 1'b0;
      w_count  <= 2'd0;
      w_beat   <= 1'b0;
      w_hit    <= 3'd0;
      w_half   <= 3'd0;
      r_busy   <= 1'b0;
      r_count  <= 2'd0;
    end else begin
      w_hit   <= w_hit_after;
      w_half  <= w_half_after;
      w_count <= w_count_after;
      w_beat  <= w_beat ^ w_take;
      if (store && w_strb) stored <= w_data;
      if (r_accept) begin
        r_busy  <= 1'b1;
        r_count <= 2'd0;
        r_addr  <= mem_req.addr;
        r_data  <= stored;
      end else if (r_give) begin
        r_count <= r_count + 2'd1;
        if (r_count == 2'd3) r_busy <= 1'b0;
      end
      if (hit && write && hready && lanes[Bit/8]) want <= req_i.wdata[Bit];
      // The change, and then the notice of it. There can also be notices of other lines.
      if (told) begin
        notice_q <= 1'b0;
        if (line_q == followed[24:5] || !Data) window <= 1'b0;
      end else if (!notice_q && (window || notice_i)) begin
        notice_q <= 1'b1;
        line_q   <= window ? followed[24:5] : notice_line_i & 20'((1 << (MemBits - 5)) - 1);
      end
      if (ext) begin
        old    <= want;
        want   <= ext_data_i;
        stored <= ext_data_i;
        window <= 1'b1;
      end
    end
  end

  always_comb begin
    if (stalled) assume (req_i.wdata[Bit] == wdata_q);
    assume (req_i.size <= 3'd2);
    assume (req_i.size != 3'd2 || req_i.addr[1:0] == 2'd0);
    assume (req_i.size != 3'd1 || !req_i.addr[0]);
    // Nobody writes one word from two sides at once.
    if (window || ext_i) assume (!(hit && write));
  end

  always @(posedge clk_i) begin
    if (rst_n) begin
      if (hit && !write && rsp.ready) begin
        Read_A: assert (rsp.rdata[Bit] == want || (window && rsp.rdata[Bit] == old));
      end
      if (!owner) Quiet_A: assert (rsp.ready);
      NoError_A: assert (!rsp.resp);
      if (idle) Drained_A: assert (stored == want);
      // The memory's rules: one read at a time, of a line with no write on its way
      if (r_accept) begin
        OneRead_A: assert (!r_busy && mem_req.len == 3'd1);
        if (mem_req.addr[24:5] == followed[24:5]) begin
          Order_A: assert (stored == want);
        end
      end
      if (w_accept) Burst_A: assert (mem_req.len == 3'd0);
      if (hit && !write && rsp.ready) begin
        Fill_C:  cover (r_give);
        Again_C: cover (!r_busy && w_count == 2'd0 && rsp.rdata[Bit]);
        Old_C:   cover (window && rsp.rdata[Bit] != want);
      end
      if (Data) Full_C: cover (w_count == 2'd2 && hit && write && hready);
    end
  end

  /////////////////////////////////
  // Facts that the proof needs  //
  /////////////////////////////////

  localparam int unsigned IndexBits = $clog2(SizeBytes / 32);
  localparam int unsigned TagBits   = 20 - IndexBits;

  function automatic logic fresh(logic value);    // what the CPU may see
    return (value == want) || (window && value == old);
  endfunction

  // The followed word in the cache
  logic [IndexBits-1:0] f_index;
  logic                 cached, held, filling, arrived;
  assign f_index = followed[5+:IndexBits];
  assign cached  = (dut.u_tags.mem[f_index][TagBits:0] == {1'b1, followed[24-:TagBits]}) &
                   ~(dut.flushing_q & (f_index >= dut.flush_cnt_q));
  assign held    = followed[2] ? dut.gen_word[1].u_data.mem[followed[3+:IndexBits+2]][Bit] :
                                 dut.gen_word[0].u_data.mem[followed[3+:IndexBits+2]][Bit];
  assign filling = dut.fill_q & (dut.fill_addr_q[24:5] == followed[24:5]);
  assign arrived = filling & dut.fill_got_q[followed[4:3]];

  // The last look-up
  logic [24:3] look_q;
  logic [1:0]  clash_q;                           // this half was written at the same time
  always @(posedge clk_i) begin
    look_q  <= dut.look;
    clash_q <= '0;
    for (int i = 0; i < 2; i++) begin
      if (dut.fill_we) begin
        clash_q[i] <= (dut.look[3+:IndexBits+2] == {dut.fill_addr_q[5+:IndexBits], dut.fill_beat});
      end else if (dut.store_we && dut.addr_q[2] == 1'(i)) begin
        clash_q[i] <= (dut.look[3+:IndexBits+2] == dut.addr_q[3+:IndexBits+2]);
      end
    end
  end

  // The queue, applied to the memory in order, gives what the CPU must see.
  logic [3:0][24:2] q_addr;
  logic [3:0]       q_data, q_strb, q_valid, q_asked;
  logic [2:0]       q_count;
  logic             applied;
  always_comb begin
    for (int i = 0; i < 4; i++) begin
      q_addr[i]  = dut.queue_addr_q[dut.pop_ptr_q + 2'(i)];
      q_data[i]  = dut.queue_data_q[dut.pop_ptr_q + 2'(i)][Bit];
      q_strb[i]  = dut.queue_strb_q[dut.pop_ptr_q + 2'(i)][Bit/8];
      q_valid[i] = dut.valid_q[dut.pop_ptr_q + 2'(i)];
      q_asked[i] = dut.asked_q[dut.pop_ptr_q + 2'(i)];
    end
    q_count = 3'($countones(q_valid));
    applied = stored;
    for (int i = 0; i < 4; i++) begin
      if (q_valid[i] && q_strb[i] && q_addr[i] == followed) applied = q_data[i];
    end
  end

  logic [3:0] got;
  always_comb begin
    got = '0;
    for (int i = 0; i < 4; i++) if (2'(i) < dut.fill_cnt_q) got[dut.fill_addr_q[4:3] ^ 2'(i)] = 1'b1;
  end

  always @(posedge clk_i) begin
    if (rst_n) begin
      Cached_A:  assert (!cached || fresh(held));
      Arrived_A: assert (!arrived || fresh(held));
      Coming_A:  assert (!(r_busy && filling) || fresh(r_data));
      // The line that is on its way, as both sides see it
      Fill_A:    assert (dut.fill_q == (dut.fill_req_q ^ r_busy) && !(dut.fill_req_q && r_busy));
      Beat_A:    assert (!r_busy || (r_addr == dut.fill_addr_q && r_count == dut.fill_cnt_q));
      First_A:   assert (!dut.fill_req_q || dut.fill_cnt_q == 2'd0);
      Got_A:     assert (!dut.fill_q || dut.fill_got_q == got);
      Invalid_A: assert (!dut.fill_q || !dut.u_tags.mem[dut.fill_addr_q[5+:IndexBits]][TagBits]);
      // The data phase, and the look-up that belongs to it
      Phase_A:   assert (dut.busy_q == owner && (!owner || (dut.addr_q == addr && dut.write_q == write &&
                                                            dut.size_q == size && look_q == addr[24:3])));
      Range_A:   assert (!owner || (addr >> MemBits) == '0);
      Tag_A:     assert (!dut.tag_ok_q || dut.tag_rdata == dut.u_tags.mem[look_q[5+:IndexBits]]);
      Low_A:     assert (clash_q[0] || dut.data_rdata[0][Bit] ==
                                       dut.gen_word[0].u_data.mem[look_q[3+:IndexBits+2]][Bit]);
      High_A:    assert (clash_q[1] || dut.data_rdata[1][Bit] ==
                                       dut.gen_word[1].u_data.mem[look_q[3+:IndexBits+2]][Bit]);
      if (hit) begin
        Bypass_A:  assert (!dut.bypass_q || !cached || dut.bypass_data_q[Bit] == held);
        FillHit_A: assert (!dut.fill_hit_q || (!clash_q[followed[2]] && (arrived || cached)));
        Clash_A:   assert (!clash_q[followed[2]] || dut.bypass_q || !(dut.tag_ok_q && cached));
      end
      Never_A:   assert (Data || (!dut.bypass_q && !dut.write_q && dut.valid_q == '0 && w_count == 2'd0));
      // The write queue, as both sides see it
      Queue_A:   assert (q_valid == 4'((5'd1 << q_count) - 5'd1) && dut.push_ptr_q == dut.pop_ptr_q + 2'(q_count));
      Asked_A:   assert (q_asked == 4'((5'd1 << w_count) - 5'd1) && 3'(w_count) <= q_count &&
                         dut.ask_ptr_q == dut.pop_ptr_q + w_count && dut.beat_q == w_beat &&
                         (!w_beat || w_count != 2'd0));
      Where_A:   assert ((w_count < 2'd1 || (w_hit[0] == (q_addr[0][24:4] == followed[24:4]) && w_half[0] == q_addr[0][3])) &&
                         (w_count < 2'd2 || (w_hit[1] == (q_addr[1][24:4] == followed[24:4]) && w_half[1] == q_addr[1][3])) &&
                         (w_count < 2'd3 || (w_hit[2] == (q_addr[2][24:4] == followed[24:4]) && w_half[2] == q_addr[2][3])));
      Applied_A: assert (applied == want);
      Half_A:    assert (!w_beat || !q_strb[0] || q_addr[0] != followed || q_count != 3'd1 || stored == want);
      if (filling) begin
        NoStore_A: assert (!(q_valid[0] && q_addr[0][24:5] == followed[24:5]) &&
                           !(q_valid[1] && q_addr[1][24:5] == followed[24:5]) &&
                           !(q_valid[2] && q_addr[2][24:5] == followed[24:5]) &&
                           !(q_valid[3] && q_addr[3][24:5] == followed[24:5]));
      end
    end
  end

  if (Data) begin : gen_snoop_facts
    logic looking;                                // the snoop has passed the point where old data could come
    assign looking = dut.gen_snoop.looked_q | dut.drop_q;
    always @(posedge clk_i) begin
      if (rst_n) begin
        Copy_A:   assert (dut.flushing_q || (dut.gen_snoop.u_tag_copy.mem[0] == dut.u_tags.mem[0] &&
                                             dut.gen_snoop.u_tag_copy.mem[1] == dut.u_tags.mem[1]));
        Snoop_A:  assert (!(dut.gen_snoop.looked_q && dut.drop_q) && (!looking || notice_q));
        Looked_A: assert (!dut.gen_snoop.looked_q || dut.flushing_q ||
                          dut.gen_snoop.copy_rdata == dut.gen_snoop.u_tag_copy.mem[line_q[5+:IndexBits]]);
        if (looking && window && line_q == followed[24:5]) begin
          New_A: assert (!filling || (!r_busy || r_data == want) && (!arrived || held == want));
        end
        SnoopFlush_A: assert (!looking || !dut.flushing_q);
      end
    end
  end else begin : gen_flush_facts
    always @(posedge clk_i) begin
      if (rst_n) begin
        // A line can start to arrive in the clock in which the flush starts, but that is after the change.
        Empty_A:  assert (!(dut.flushed_q && notice_q) || (!cached && !dut.tag_ok_q));
        Reset_A:  assert (!dut.flushing_q || notice_q || !dut.fill_q);
        if ((dut.flushing_q || dut.flushed_q) && notice_q && filling) begin
          Newer_A: assert ((!r_busy || r_data == want) && (!arrived || held == want));
        end
      end
    end
  end

endmodule
