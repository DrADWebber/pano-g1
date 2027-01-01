// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The USB block and the bus bridge behind it, with a memory of 16-bit words in the chip's place.

module usb_tb (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  input  logic                   chip_irq_ni,
  input  logic                   scl_i,          // what others do to the lines
  input  logic                   sda_i,
  output logic                   scl_o,          // the lines
  output logic                   sda_o,

  output logic                   ready_o,
  output int unsigned            reads_o,
  output int unsigned            writes_o,
  output logic [17:1]            last_addr_o
);

  pano_g1_pkg::usb_req_t req;
  pano_g1_pkg::usb_rsp_t rsp;
  pano_g1_pkg::pad_out_t scl, sda;
  logic                  ready, irq_n, usb_rst_n, hub_rst_n, cs_n, rd_n, wr_n, oe;
  logic [17:1]           addr;
  logic [15:0]           wdata, rdata;

  assign scl_o = scl_i & (~scl.oe | scl.o);
  assign sda_o = sda_i & (~sda.oe | sda.o);

  apb_usb u_dut (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .irq_o,
    .usb_ready_i(ready),
    .usb_req_o  (req),
    .usb_rsp_i  (rsp),
    .usb_irq_ni (irq_n),
    .scl_o      (scl),
    .scl_i      (scl_o),
    .sda_o      (sda),
    .sda_i      (sda_o)
  );

  usb_host_if #(
    .RstHoldCycles(20),
    .RstWaitCycles(200)
  ) u_if (
    .clk_i,
    .rst_ni,
    .ready_o      (ready),
    .req_i        (req),
    .rsp_o        (rsp),
    .irq_o        (irq_n),
    .usb_rst_no   (usb_rst_n),
    .usb_cs_no    (cs_n),
    .usb_rd_no    (rd_n),
    .usb_wr_no    (wr_n),
    .usb_addr_o   (addr),
    .usb_data_o   (wdata),
    .usb_data_oe_o(oe),
    .usb_data_i   (rdata),
    .usb_irq_i    (chip_irq_ni),
    .hub_rst_no   (hub_rst_n)
  );

  // The chip gives nothing useful while it is not read.
  logic [15:0] mem [2**17];
  logic        rd_nq, wr_nq;

  assign rdata = (!cs_n && !rd_n) ? mem[addr] : 16'hDEAD;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_nq       <= 1'b1;
      wr_nq       <= 1'b1;
      reads_o     <= 0;
      writes_o    <= 0;
      last_addr_o <= '0;
    end else begin
      rd_nq <= rd_n;
      wr_nq <= wr_n;
      if (!rd_nq && rd_n) begin
        reads_o     <= reads_o + 1;
        last_addr_o <= addr;
      end
      if (!wr_nq && wr_n) begin
        mem[addr]   <= wdata;
        writes_o    <= writes_o + 1;
        last_addr_o <= addr;
      end
    end
  end

  // The resets and the drivers have tests of their own, in tb_usb_host_if.
  logic unused;
  assign unused = ^{usb_rst_n, hub_rst_n, oe};
  assign ready_o = ready;

endmodule
