// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The pins of the USB chip: the bus is never driven from both sides, everything is stable around the strobes, and
// every access is answered once. Times are in clocks of 40 ns, with the settings of our design.

module fv_usb_host_if (
  input logic                  clk_i,
  input pano_g1_pkg::usb_req_t req_i,
  input logic [15:0]           data_i,
  input logic                  irq_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_g1_pkg::usb_rsp_t rsp;
  logic                  ready, irq, chip_rst_n, cs_n, rd_n, wr_n, oe, hub_rst_n;
  logic [17:1]           addr;
  logic [15:0]           data;

  usb_host_if #(
    .RstHoldCycles(3),
    .RstWaitCycles(3)
  ) dut (
    .clk_i,
    .rst_ni       (rst_n),
    .ready_o      (ready),
    .req_i,
    .rsp_o        (rsp),
    .irq_o        (irq),
    .usb_rst_no   (chip_rst_n),
    .usb_cs_no    (cs_n),
    .usb_rd_no    (rd_n),
    .usb_wr_no    (wr_n),
    .usb_addr_o   (addr),
    .usb_data_o   (data),
    .usb_data_oe_o(oe),
    .usb_data_i   (data_i),
    .usb_irq_i    (irq_i),
    .hub_rst_no   (hub_rst_n)
  );

  logic                  cs_n_q = 1'b1, rd_n_q = 1'b1, wr_n_q = 1'b1, oe_q = 1'b0;
  logic                  running = 1'b0;       // an access was granted and not answered
  logic                  waiting = 1'b0;
  logic [2:0]            low = '0, high = '1, since_rd = '1;
  logic [17:1]           addr_q;
  logic [15:0]           data_q;
  pano_g1_pkg::usb_req_t req_q, now;

  // What the chip drove in the last clock of the strobe
  logic [15:0] kept_q;
  always @(posedge clk_i) if (!rd_n) kept_q <= data_i;

  always_comb if (waiting) assume (req_i == req_q);

  always @(posedge clk_i) begin
    req_q   <= req_i;
    waiting <= rst_n & req_i.req & ~rsp.gnt;
    {cs_n_q, rd_n_q, wr_n_q, oe_q} <= {cs_n, rd_n, wr_n, oe};
    addr_q   <= addr;
    data_q   <= data;
    low      <= (rd_n && wr_n) ? 3'd0 : (low == '1) ? low : low + 3'd1;
    high     <= (!rd_n || !wr_n) ? 3'd0 : (high == '1) ? high : high + 3'd1;
    since_rd <= !rd_n ? 3'd0 : (since_rd == '1) ? since_rd : since_rd + 3'd1;
    if (rst_n) begin
      if (rsp.gnt) begin
        running <= 1'b1;
        now     <= req_i;
      end else if (rsp.rvalid) begin
        running <= 1'b0;
      end

      OneStrobe_A: assert (rd_n || wr_n);
      Select_A:    assert ((rd_n && wr_n) || (!cs_n && !cs_n_q));
      InReset_A:   assert (cs_n || (chip_rst_n && hub_rst_n && ready));
      // We drive for writes only, and long after the chip has stopped.
      Drive_A:     assert (!oe || (rd_n && since_rd >= 3'd4));
      WriteOe_A:   assert (wr_n || (oe && oe_q));
      // Address and data are stable from the clock before the strobe until the one after it.
      if (!cs_n && !cs_n_q) Address_A: assert (addr == addr_q);
      if (!wr_n || !wr_n_q) Stable_A:  assert (oe && data == data_q);
      if (!rd_n_q || !wr_n_q) Hold_A:  assert (!cs_n && addr == addr_q);
      // 120 ns wide, and at least 240 ns apart
      if (low != '0 && rd_n && wr_n) Width_A: assert (low == 3'd3);
      if (low == '0 && !(rd_n && wr_n)) Gap_A: assert (high >= 3'd6);
      // The access is the one that was asked for, and is answered once.
      if (!cs_n) Asked_A: assert (running && addr == now.addr && (!rd_n -> !now.we) && (!wr_n -> now.we));
      if (!wr_n) Data_A: assert (data == now.wdata);
      if (rsp.gnt) Free_A: assert (!running && req_i.req);
      if (rsp.rvalid) Answer_A: assert (running && high == 3'd1);
      if (rsp.rvalid && !now.we) Read_A: assert (rsp.rdata == kept_q);
      Write_C: cover (rsp.rvalid && now.we);
      Two_C:   cover (rsp.gnt && since_rd == 3'd5);
    end
  end

endmodule
