// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// RISC-V machine timer. mtime counts every clock cycle, and the interrupt is high while
// mtime >= mtimecmp.
//
//   0x0 mtime (low)   0x4 mtime (high)   0x8 mtimecmp (low)   0xC mtimecmp (high)

module apb_timer (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o
);

  logic [63:0]     mtime_q, mtime_d, mtimecmp_q, mtimecmp_d;
  logic            irq_q;
  logic            write, valid_addr;
  logic [3:0][31:0] regs;

  assign write      = apb_i.psel & apb_i.penable & apb_i.pwrite;
  assign valid_addr = (apb_i.paddr[11:4] == '0);
  assign regs       = {mtimecmp_q, mtime_q};

  always_comb begin
    mtime_d    = mtime_q + 64'd1;
    mtimecmp_d = mtimecmp_q;
    if (write && valid_addr) begin
      for (int unsigned i = 0; i < 4; i++) begin
        if (apb_i.pstrb[i]) begin
          unique case (apb_i.paddr[3:2])
            2'd0:    mtime_d[8*i+:8]       = apb_i.pwdata[8*i+:8];
            2'd1:    mtime_d[32+8*i+:8]    = apb_i.pwdata[8*i+:8];
            2'd2:    mtimecmp_d[8*i+:8]    = apb_i.pwdata[8*i+:8];
            default: mtimecmp_d[32+8*i+:8] = apb_i.pwdata[8*i+:8];
          endcase
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mtime_q    <= '0;
      mtimecmp_q <= '1;
      irq_q      <= 1'b0;
    end else begin
      mtime_q    <= mtime_d;
      mtimecmp_q <= mtimecmp_d;
      irq_q      <= (mtime_q >= mtimecmp_q);
    end
  end

  assign irq_o         = irq_q;
  assign apb_o.pready  = 1'b1;
  assign apb_o.pslverr = 1'b0;
  assign apb_o.prdata  = valid_addr ? regs[apb_i.paddr[3:2]] : '0;

  logic unused_apb;
  assign unused_apb = ^{apb_i.paddr[31:12], apb_i.paddr[1:0]};

endmodule
