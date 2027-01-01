// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Each AHB transfer makes exactly one correct APB access and returns its result. Other devices on the
// bus may stall it, and the APB side may take any time to answer.

module fv_ahb_to_apb (
  input logic                   clk_i,
  input logic                   other_ready_i,
  input pano_soc_pkg::ahb_req_t req_i,
  input pano_soc_pkg::apb_rsp_t apb_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::ahb_rsp_t rsp;
  pano_soc_pkg::apb_req_t apb;
  logic                   hready;

  ahb_to_apb dut (
    .clk_i,
    .rst_ni  (rst_n),
    .hready_i(hready),
    .req_i,
    .rsp_o   (rsp),
    .apb_o   (apb),
    .apb_i
  );

  logic        owner;         // the bridge has the data phase
  logic        ended;         // its APB access is over
  logic [31:0] addr, rdata, wdata_q;
  logic [3:0]  strb;
  logic        write, error, stalled;
  logic        setup_q, access_q, error_first_q;
  logic        apb_end;
  assign hready  = owner ? rsp.ready : other_ready_i;
  assign apb_end = apb.psel & apb.penable & apb_i.pready;

  function automatic logic [3:0] lanes(logic [2:0] size, logic [1:0] offset);
    if (size == 3'd0) return 4'd1 << offset;
    if (size == 3'd1) return offset[1] ? 4'b1100 : 4'b0011;
    return 4'b1111;
  endfunction

  always_comb begin
    if (stalled) assume (req_i.wdata == wdata_q);   // AHB-Lite rule for the CPU
  end

  always @(posedge clk_i) begin
    wdata_q       <= req_i.wdata;
    stalled       <= rst_n & ~hready;
    setup_q       <= rst_n & apb.psel & ~apb.penable;
    access_q      <= rst_n & apb.psel & apb.penable & ~apb_i.pready;
    error_first_q <= rst_n & rsp.resp & ~rsp.ready;
    if (!rst_n) begin
      owner <= 1'b0;
      ended <= 1'b0;
    end else if (hready) begin
      owner <= req_i.trans[1];
      ended <= 1'b0;
      addr  <= req_i.addr;
      write <= req_i.write;
      strb  <= req_i.write ? lanes(req_i.size, req_i.addr[1:0]) : 4'd0;
    end else if (apb_end) begin
      ended <= 1'b1;
      error <= apb_i.pslverr;
      rdata <= apb_i.prdata;
    end

    if (rst_n) begin
      // APB protocol
      Enable_A: assert (apb.penable == (setup_q | access_q));
      Held_A:   assert (!(setup_q | access_q) || apb.psel);
      // The access is the one that was asked for, and there is only one.
      if (apb.psel) begin
        Owner_A: assert (owner && !ended);
        Addr_A:  assert (apb.paddr == {addr[31:2], 2'b00});
        Kind_A:  assert (apb.pwrite == write && apb.pstrb == strb);
        Wdata_A: assert (apb.pwdata == req_i.wdata);
      end
      // The AHB response
      if (!owner) Idle_A: assert (rsp.ready && !rsp.resp && !apb.psel);
      if (owner && rsp.ready) begin
        Ended_A: assert (ended && rsp.resp == error);
        Rdata_A: assert (rsp.rdata == rdata);
        Error_A: assert (rsp.resp == error_first_q);
      end
      if (error_first_q) ErrorLast_A: assert (rsp.resp && rsp.ready);
      if (owner && !ended) Busy_A: assert (apb.psel);
      if (ended) Finish_A: assert (rsp.ready || error);
      if (ended) Match_A: assert (dut.rdata_q == rdata);
      Error_C: cover (owner && rsp.ready && rsp.resp);
      Back2Back_C: cover (owner && rsp.ready && req_i.trans[1] && write);
    end
  end

endmodule
