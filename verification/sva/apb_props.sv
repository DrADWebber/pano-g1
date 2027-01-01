// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// APB4 protocol rules. Bound to the APB demultiplexer's requester side.

module apb_props (
  input logic                   clk_i,
  input logic                   rst_ni,
  input pano_soc_pkg::apb_req_t req_i,
  input pano_soc_pkg::apb_rsp_t rsp_i
);

  // Registers and inputs hold random values until the first reset, so wait for it.
  logic armed = 1'b0;
  always @(posedge clk_i) begin
    if (!rst_ni) armed <= 1'b1;
  end

  // An access is one setup cycle followed by access cycles until PREADY.
  a_setup_to_access: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (req_i.psel && !req_i.penable) |=> (req_i.psel && req_i.penable));
  a_enable_needs_sel: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      req_i.penable |-> req_i.psel);
  a_access_ends: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (req_i.psel && req_i.penable && rsp_i.pready) |=> !req_i.penable);
  a_wait: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (req_i.psel && req_i.penable && !rsp_i.pready) |=> req_i.penable);

  // The request must not change between setup and the end of the access.
  a_stable: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (req_i.psel && !(req_i.penable && rsp_i.pready)) |=>
      (req_i.paddr == $past(req_i.paddr)) && (req_i.pwrite == $past(req_i.pwrite)) &&
      (req_i.pstrb == $past(req_i.pstrb)) &&
      (!req_i.pwrite || req_i.pwdata == $past(req_i.pwdata)));

  a_no_read_strobes: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      (req_i.psel && !req_i.pwrite) |-> (req_i.pstrb == '0));
  a_error_only_at_end: assert property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      rsp_i.pslverr |-> (req_i.psel && req_i.penable && rsp_i.pready));

  c_write: cover property (@(posedge clk_i) disable iff (!rst_ni || !armed)
      req_i.psel && req_i.penable && req_i.pwrite);
  c_error: cover property (@(posedge clk_i) disable iff (!rst_ni || !armed) rsp_i.pslverr);

endmodule
