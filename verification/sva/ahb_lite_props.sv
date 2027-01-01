// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// AHB-Lite protocol rules for the manager and the subordinates. Bound to the bus demultiplexers.

module ahb_lite_props (
  input logic                   clk_i,
  input logic                   rst_ni,
  input pano_soc_pkg::ahb_req_t req_i,
  input pano_soc_pkg::ahb_rsp_t rsp_i
);

  // Registers and inputs hold random values until the first reset, so wait for it.
  logic armed = 1'b0;
  always @(posedge clk_i) begin
    if (!rst_ni) armed <= 1'b1;
  end

  logic waiting;
  assign waiting = ~rsp_i.ready & ~rsp_i.resp;

  // The manager must hold the address phase through wait states.
  a_hold_addr: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (waiting && req_i.trans[1]) |=> (req_i.trans == $past(req_i.trans)) &&
      (req_i.addr == $past(req_i.addr)) && (req_i.write == $past(req_i.write)) &&
      (req_i.size == $past(req_i.size)));

  // Addresses must be aligned to the transfer size, which is at most 32 bits.
  a_aligned: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      req_i.trans[1] |-> (req_i.size <= 3'd2) &&
      ((req_i.addr[1:0] & 2'((3'd1 << req_i.size[1:0]) - 3'd1)) == 2'd0));

  // An error response takes two cycles: not ready, then ready.
  a_error_first: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (rsp_i.resp && !rsp_i.ready) |=> (rsp_i.resp && rsp_i.ready));
  a_error_last: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (rsp_i.resp && rsp_i.ready) |-> $past(rsp_i.resp && !rsp_i.ready));

  // A longer wait than this is a hang. The slowest access is a load from the SDRAM of a line that is still
  // in the write queue. It waits for four stores, with an instruction fetch and a burst of the copy engine
  // after each, and a refresh, all in different rows of the same bank: about 140 clocks. The SDRAM may take longer only while it starts up after a reset. Both counters stop at their highest value, so a hang that begins
  // during that time is reported at the end of it.
  localparam logic [12:0] StartupClocks = 13'd5200;
  logic [12:0] age_q;
  logic [7:0]  wait_cnt_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      age_q      <= '0;
      wait_cnt_q <= '0;
    end else begin
      age_q <= (age_q == StartupClocks) ? age_q : age_q + 13'd1;
      if (rsp_i.ready) begin
        wait_cnt_q <= '0;
      end else if (wait_cnt_q != '1) begin
        wait_cnt_q <= wait_cnt_q + 8'd1;
      end
    end
  end
  a_no_hang: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (age_q == StartupClocks) |-> (wait_cnt_q < 8'd170));

  c_error: cover property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      rsp_i.resp && rsp_i.ready);
  c_wait:  cover property (@(posedge clk_i) disable iff (!rst_ni || !armed) waiting);
  c_byte:  cover property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      req_i.trans[1] && req_i.write && req_i.size == 3'd0);

endmodule
