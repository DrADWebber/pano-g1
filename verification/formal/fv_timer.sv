// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The timer matches the specification: byte writes, counting and the interrupt.

module fv_timer (
  input logic                   clk_i,
  input pano_soc_pkg::apb_req_t apb_i
);

  // Reset is active in the first clock only.
  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::apb_rsp_t rsp;
  logic                   irq;

  apb_timer dut (
    .clk_i,
    .rst_ni(rst_n),
    .apb_i,
    .apb_o (rsp),
    .irq_o (irq)
  );

  // Reference: 16 bytes, of which the first 8 count
  logic [15:0][7:0] ref_q;
  logic [63:0]      next;
  logic             write, due_q;
  assign next  = ref_q[7:0] + 64'd1;
  assign write = apb_i.psel & apb_i.penable & apb_i.pwrite & (apb_i.paddr[11:4] == 8'd0);

  for (genvar i = 0; i < 16; i++) begin : gen_byte
    logic hit;
    assign hit = write & (apb_i.paddr[3:2] == 2'(i / 4)) & apb_i.pstrb[i % 4];
    always @(posedge clk_i) begin
      if (!rst_n)     ref_q[i] <= (i < 8) ? 8'h00 : 8'hFF;
      else if (hit)   ref_q[i] <= apb_i.pwdata[8 * (i % 4) +: 8];
      else if (i < 8) ref_q[i] <= next[8 * (i % 8) +: 8];
    end
  end

  always @(posedge clk_i) begin
    due_q <= rst_n & (ref_q[7:0] >= ref_q[15:8]);
    if (rst_n) begin
      State_A: assert ({dut.mtimecmp_q, dut.mtime_q} == ref_q);
      Irq_A:   assert (irq == due_q);
      Ready_A: assert (rsp.pready && !rsp.pslverr);
      if (apb_i.paddr[11:4] == 8'd0) begin
        Read_A: assert (rsp.prdata == ref_q[4 * apb_i.paddr[3:2] +: 4]);
      end else begin
        Zero_A: assert (rsp.prdata == 32'd0);
      end
      Irq_C: cover (irq && ref_q[15:8] > 64'd3);
    end
  end

endmodule
