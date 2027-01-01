// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Cache between an emulated machine, which reads and writes single bytes, and the SDRAM.
//
// Direct mapped, with lines of 32 bytes. Written data stays here until its place is needed. A line that
// has to go moves to a buffer while the new one is on its way, and is written afterwards.
//
// An access takes 2 clocks if the line is here. If not, a read gets its byte with the first data that arrives.

module machine_cache #(
  parameter int unsigned  AddrWidth = 21,
  parameter int unsigned  SizeBytes = 4096
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic [24:AddrWidth]    base_i,       // where the machine's memory is in the SDRAM

  // Hold until ready, with the data in the same clock.
  input  logic                   valid_i,
  input  logic                   we_i,
  input  logic [AddrWidth-1:0]   addr_i,
  input  logic [7:0]             wdata_i,
  output logic                   ready_o,
  output logic [7:0]             rdata_o,

  // Write everything back and forget it. Hold until flushed.
  input  logic                   flush_i,
  output logic                   flushed_o,

  output pano_soc_pkg::mem_req_t mem_req_o,
  input  pano_soc_pkg::mem_rsp_t mem_rsp_i
);

  localparam int unsigned IdxWidth = $clog2(SizeBytes / 32);
  localparam int unsigned TagWidth = AddrWidth - IdxWidth - 5;

  typedef logic [IdxWidth-1:0] idx_t;
  typedef logic [TagWidth-1:0] tag_t;

  typedef enum logic [2:0] {
    StClear, StLookup, StAnswer, StMiss, StFill, StFlush, StFlushed
  } state_e;

  state_e      state_q;
  idx_t        walk_q;                         // for clearing and flushing

  //////////
  // Tags //
  //////////

  typedef struct packed {
    logic valid;
    logic dirty;
    tag_t tag;
  } entry_t;

  entry_t      entries [SizeBytes / 32];
  entry_t      entry, entry_q, entry_new;
  logic        entry_we;
  idx_t        idx;
  tag_t        tag;
  logic        hit_q, walking;

  assign walking = (state_q inside {StClear, StFlush, StFlushed});
  assign idx     = walking ? walk_q : addr_i[5+:IdxWidth];
  assign tag     = addr_i[AddrWidth-1:IdxWidth+5];
  assign entry   = entries[idx];

  always_ff @(posedge clk_i) begin
    if (entry_we) entries[idx] <= entry_new;
  end

  //////////
  // Data //
  //////////

  logic                 ram_re;
  logic [IdxWidth+1:0]  ram_raddr, ram_waddr;
  logic [63:0]          ram_rdata, ram_wdata;
  logic [1:0]           ram_we;

  for (genvar i = 0; i < 2; i++) begin : gen_ram
    prim_ram_1r1w_2clk #(
      .Depth(SizeBytes / 8)
    ) u_ram (
      .clk_w_i (clk_i),
      .w_en_i  (ram_we[i]),
      .w_addr_i(ram_waddr),
      .w_data_i(ram_wdata[32*i+:32]),
      .clk_r_i (clk_i),
      .r_en_i  (ram_re),
      .r_addr_i(ram_raddr),
      .r_data_o(ram_rdata[32*i+:32])
    );
  end

  function automatic logic [7:0] byte_of(logic [63:0] beat, logic [2:0] at);
    logic [31:0] w;
    logic [15:0] h;
    w = at[2] ? beat[63:32] : beat[31:0];
    h = at[1] ? w[31:16] : w[15:0];
    return at[0] ? h[15:8] : h[7:0];
  endfunction

  //////////////////////////
  // The line that leaves //
  //////////////////////////

  logic [63:0]            old [4];
  logic                   save_q;              // a line is on its way from the RAM to the buffer
  logic [1:0]             save_beat_q;         // that the RAM shows now
  logic                   save_read;
  logic [1:0]             save_next;
  logic                   old_full_q;          // the buffer has a line that the SDRAM has not
  logic                   old_asked_q;
  logic [AddrWidth-1:5]   old_line_q;
  logic [1:0]             old_beat_q;
  logic                   leave;               // the line at idx has to go

  assign save_read = save_q & (save_beat_q != 2'd3);
  assign save_next = save_beat_q + 2'd1;

  always_ff @(posedge clk_i) begin
    if (save_q) old[save_beat_q] <= ram_rdata;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      save_q      <= 1'b0;
      save_beat_q <= '0;
      old_full_q  <= 1'b0;
      old_asked_q <= 1'b0;
      old_line_q  <= '0;
      old_beat_q  <= '0;
    end else begin
      if (leave) begin
        save_q      <= 1'b1;
        save_beat_q <= '0;
        old_full_q  <= 1'b1;
        old_line_q  <= {walking ? entry.tag : entry_q.tag, idx};
      end else if (save_q) begin
        save_beat_q <= save_next;
        if (save_beat_q == 2'd3) save_q <= 1'b0;
      end
      if (mem_req_o.valid && mem_req_o.write && mem_rsp_i.ready) old_asked_q <= 1'b1;
      if (mem_rsp_i.wready) begin
        old_beat_q <= old_beat_q + 2'd1;
        if (old_beat_q == 2'd3) begin
          old_full_q  <= 1'b0;
          old_asked_q <= 1'b0;
        end
      end
    end
  end

  //////////////
  // Requests //
  //////////////

  logic [1:0] beat_q, fill_beat;
  logic       want_fill;
  // The machine may already want something else while the rest of a line arrives.
  idx_t       fill_idx_q;
  logic [1:0] fill_first_q;

  assign want_fill = (state_q == StMiss);
  assign fill_beat = fill_first_q ^ beat_q;    // the needed beat first, then the rest of its block

  // The new line comes first, and the old one is written after it.
  always_comb begin
    mem_req_o       = '0;
    mem_req_o.len   = 3'd1;
    mem_req_o.wdata = old[old_beat_q];
    mem_req_o.wstrb = '1;
    if (want_fill) begin
      mem_req_o.valid = 1'b1;
      mem_req_o.addr  = {base_i, addr_i[AddrWidth-1:3]};
    end else begin
      mem_req_o.valid = old_full_q & ~old_asked_q & ~save_q & (state_q != StFill);
      mem_req_o.write = 1'b1;
      mem_req_o.addr  = {base_i, old_line_q, 2'b00};
    end
  end

  //////////////
  // Sequence //
  //////////////

  logic        hit_write, first_beat, miss, must_wait;
  logic [63:0] merged;

  assign hit_write  = (state_q == StAnswer) & hit_q & we_i;
  assign miss       = (state_q == StAnswer) & ~hit_q;
  // The buffer still has a line, and this miss needs it or may want that very line.
  assign must_wait  = old_full_q;
  assign first_beat = (state_q == StFill) & mem_rsp_i.rvalid & (beat_q == '0);
  assign leave      = (miss & ~must_wait & entry_q.valid & entry_q.dirty) |
                      ((state_q == StFlush) & ~old_full_q & entry.valid & entry.dirty);

  assign ready_o   = ((state_q == StAnswer) & hit_q) | (first_beat & ~we_i);
  assign rdata_o   = byte_of((state_q == StFill) ? mem_rsp_i.rdata : ram_rdata, addr_i[2:0]);
  assign flushed_o = (state_q == StFlushed) & ~old_full_q;

  always_comb begin
    merged = ram_rdata;
    for (int unsigned i = 0; i < 8; i++) begin
      if (addr_i[2:0] == 3'(i)) merged[8*i+:8] = wdata_i;
    end
  end

  always_comb begin
    ram_re    = 1'b1;
    ram_raddr = addr_i[3+:IdxWidth+2];
    if (leave) ram_raddr = {idx, 2'd0};
    else if (save_read) ram_raddr = {old_line_q[5+:IdxWidth], save_next};
    ram_we    = '0;
    ram_waddr = addr_i[3+:IdxWidth+2];
    ram_wdata = merged;
    if (hit_write) ram_we = addr_i[2] ? 2'b10 : 2'b01;
    if (state_q == StFill && mem_rsp_i.rvalid) begin
      ram_we    = 2'b11;
      ram_waddr = {fill_idx_q, fill_beat};
      ram_wdata = mem_rsp_i.rdata;
    end

    entry_we  = 1'b0;
    entry_new = '{valid: 1'b1, dirty: 1'b0, tag: tag};
    if (state_q == StClear || (state_q == StFlush && !old_full_q)) begin
      entry_we  = 1'b1;
      entry_new = '0;
    end else if (hit_write) begin
      entry_we        = 1'b1;
      entry_new.dirty = 1'b1;
    end else if (miss && !must_wait) begin
      entry_we  = 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StClear;
      walk_q  <= '0;
      entry_q <= '0;
      hit_q   <= 1'b0;
      beat_q  <= '0;
      fill_idx_q   <= '0;
      fill_first_q <= '0;
    end else begin
      unique case (state_q)
        StClear: begin
          walk_q <= walk_q + idx_t'(1);
          if (walk_q == '1) state_q <= StLookup;
        end
        StLookup: begin
          entry_q <= entry;
          hit_q   <= entry.valid & (entry.tag == tag);
          beat_q  <= '0;
          if (flush_i) state_q <= StFlush;
          else if (valid_i && !save_q) state_q <= StAnswer;
        end
        StAnswer: begin
          if (hit_q) state_q <= StLookup;
          else if (!must_wait) state_q <= StMiss;
        end
        StMiss: begin
          fill_idx_q   <= idx;
          fill_first_q <= addr_i[4:3];
          if (mem_rsp_i.ready) state_q <= StFill;
        end
        StFill: begin
          if (mem_rsp_i.rvalid) begin
            beat_q <= beat_q + 2'd1;
            if (beat_q == 2'd3) state_q <= StLookup;
          end
        end
        StFlush: begin
          if (!old_full_q) begin
            walk_q <= walk_q + idx_t'(1);
            if (walk_q == '1) state_q <= StFlushed;
          end
        end
        StFlushed: if (!flush_i && !old_full_q) state_q <= StLookup;
        default: state_q <= StClear;
      endcase
    end
  end

endmodule
