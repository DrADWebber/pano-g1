// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Simple GPIO with fixed directions. The register layout is a subset of the Xilinx AXI GPIO
// (PG144), so Zephyr's "xlnx,xps-gpio-1.00.a" driver can use it.
//
//   0x0 outputs (read/write)   0x8 inputs (read only)
//
// The direction registers at 0x4 and 0xC ignore writes and read as zero.
//
// The inputs must already be synchronous to clk_i.

module apb_gpio #(
  parameter int unsigned NumOut = 3,
  parameter int unsigned NumIn  = 1
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic [NumOut-1:0]      gpio_o,
  input  logic [NumIn-1:0]       gpio_i
);

  logic [31:0]       wmask;
  logic [NumOut-1:0] out_q, out_d;

  always_comb begin
    for (int unsigned i = 0; i < 4; i++) begin
      wmask[8*i+:8] = {8{apb_i.pstrb[i]}};
    end
    out_d = out_q;
    if (apb_i.psel && apb_i.penable && apb_i.pwrite && apb_i.paddr[11:2] == 10'd0) begin
      out_d = (out_q & ~wmask[NumOut-1:0]) | (apb_i.pwdata[NumOut-1:0] & wmask[NumOut-1:0]);
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      out_q <= '0;
    end else begin
      out_q <= out_d;
    end
  end

  assign gpio_o        = out_q;
  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;

  always_comb begin
    unique case (apb_i.paddr[11:2])
      10'd0:   apb_o.prdata = 32'(out_q);
      10'd2:   apb_o.prdata = 32'(gpio_i);
      default: apb_o.prdata = '0;
    endcase
  end

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pwdata[31:NumOut],
                        wmask[31:NumOut]};

endmodule
