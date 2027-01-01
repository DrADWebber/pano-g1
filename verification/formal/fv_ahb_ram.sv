// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The RAM returns what was last written, for every order of reads, writes and stalls. The proof
// follows one word at an arbitrary address, which stands for all of them.

module fv_ahb_ram (
  input logic                   clk_i,
  input logic                   other_ready_i,
  input logic                   mine_i,        // the address phase is for this RAM
  input logic [31:0]            any_i,         // contents of the words that are not followed
  input pano_soc_pkg::ahb_req_t req_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  localparam int unsigned Depth = 12 * 1024;   // as in pano_g1_top

  pano_soc_pkg::ahb_req_t req;
  pano_soc_pkg::ahb_rsp_t rsp;
  logic                   hready, ram_req;
  logic [3:0]             ram_we;
  logic [13:0]            ram_addr;
  logic [31:0]            ram_wdata, ram_rdata;

  always_comb begin
    req = req_i;
    if (!mine_i) req.trans = pano_soc_pkg::HtransIdle;
  end

  ahb_ram #(
    .Depth(Depth)
  ) dut (
    .clk_i,
    .rst_ni     (rst_n),
    .hready_i   (hready),
    .req_i      (req),
    .rsp_o      (rsp),
    .ram_req_o  (ram_req),
    .ram_we_o   (ram_we),
    .ram_addr_o (ram_addr),
    .ram_wdata_o(ram_wdata),
    .ram_rdata_i(ram_rdata)
  );

  logic [13:0] followed;                       // never changes, so it can be any address
  logic [31:0] cell_q, want;                   // the followed word: in the RAM, and as it should be
  logic        owner, write, bad, wrote_before, waited, second;
  logic [31:0] addr;
  logic [2:0]  size;
  logic [31:0] wdata_q;
  logic        stalled;
  assign hready = owner ? rsp.ready : other_ready_i;

  function automatic logic [3:0] lanes(logic [2:0] s, logic [1:0] offset);
    if (s == 3'd0) return 4'd1 << offset;
    if (s == 3'd1) return offset[1] ? 4'b1100 : 4'b0011;
    return 4'b1111;
  endfunction

  always_comb begin
    assume (32'(followed) < Depth);
    if (stalled) assume (req_i.wdata == wdata_q);
    // The CPU's transfers are aligned and at most 32 bits.
    assume (req_i.size <= 3'd2);
    assume (req_i.size != 3'd2 || req_i.addr[1:0] == 2'd0);
    assume (req_i.size != 3'd1 || !req_i.addr[0]);
  end

  // The RAM, for the followed word only
  always @(posedge clk_i) begin
    followed <= followed;
    if (ram_req && ram_we == 4'd0) ram_rdata <= (ram_addr == followed) ? cell_q : any_i;
    for (int i = 0; i < 4; i++) begin
      if (rst_n && ram_req && ram_we[i] && ram_addr == followed) begin
        cell_q[8*i+:8] <= ram_wdata[8*i+:8];
      end
    end
  end

  logic hit;
  assign hit = owner & ~bad & (addr[15:2] == followed);

  always @(posedge clk_i) begin
    wdata_q <= req_i.wdata;
    stalled <= rst_n & ~hready;
    if (!rst_n) begin
      want         <= cell_q;
      owner        <= 1'b0;
      wrote_before <= 1'b0;
      second       <= 1'b0;
      waited       <= 1'b0;
      bad          <= 1'b0;
      write        <= 1'b0;
    end else begin
      if (hready) begin
        owner        <= req.trans[1];
        addr         <= req_i.addr;
        write        <= req_i.write;
        size         <= req_i.size;
        bad          <= req_i.addr[27:0] >= 28'(4 * Depth);
        wrote_before <= owner & write & ~bad;
      end
      second <= owner & bad & ~hready;
      waited <= owner & ~hready;
      if (hit && write && hready) begin
        for (int i = 0; i < 4; i++) begin
          if (lanes(size, addr[1:0])[i]) want[8*i+:8] <= req_i.wdata[8*i+:8];
        end
      end
    end

    if (rst_n) begin
      Stored_A: assert (cell_q == want);
      if (hit && !write && rsp.ready) Read_A: assert (rsp.rdata == want);
      if (!owner) Idle_A: assert (rsp.ready && !rsp.resp);
      // No wait states, except for one in a read straight after a write
      if (owner && !bad) begin
        Wait_A:  assert (rsp.ready == !(!write && wrote_before && !waited));
        Good_A:  assert (!rsp.resp);
      end
      if (owner && bad) Error_A: assert (rsp.resp && rsp.ready == second);
      // Agreement between the block's registers and this model, which the proof needs
      Write_A: assert (dut.write_q == (owner && write && !bad));
      Retry_A: assert (dut.retry_q == (owner && !write && !bad && wrote_before && !waited));
      if (owner) begin
        Addr_A: assert (dut.addr_q == addr[15:2] && dut.strb_q == lanes(size, addr[1:0]));
      end
      ErrQ_A:  assert (dut.err_q == (owner && bad) && (!owner || !bad || dut.err_last_q == second));
      WriteRead_C: cover (hit && !write && wrote_before && rsp.ready && rsp.rdata != 32'd0);
    end
  end

endmodule
