// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of usb_host_if against a model of the ISP1760 bus that checks timing.

module tb_usb_host_if;

  timeunit 1ns;
  timeprecision 1ps;

  localparam int unsigned NumAccesses = 200;

  logic                  clk = 1'b0;
  logic                  rst_n = 1'b0;
  logic                  ready, irq;
  pano_g1_pkg::usb_req_t req;
  pano_g1_pkg::usb_rsp_t rsp;
  logic                  usb_rst_n, cs_n, rd_n, wr_n, oe, hub_rst_n;
  logic                  usb_irq = 1'b0;
  logic [17:1]           addr;
  logic [15:0]           data_out;
  logic [15:0]           data_in;

  int unsigned errors = 0;
  int unsigned strobes = 0;

  always #20ns clk = ~clk;

  usb_host_if #(
    .RstHoldCycles(50),
    .RstWaitCycles(50)
  ) u_dut (
    .clk_i        (clk),
    .rst_ni       (rst_n),
    .ready_o      (ready),
    .req_i        (req),
    .rsp_o        (rsp),
    .irq_o        (irq),
    .usb_rst_no   (usb_rst_n),
    .usb_cs_no    (cs_n),
    .usb_rd_no    (rd_n),
    .usb_wr_no    (wr_n),
    .usb_addr_o   (addr),
    .usb_data_o   (data_out),
    .usb_data_oe_o(oe),
    .usb_data_i   (data_in),
    .usb_irq_i    (usb_irq),
    .hub_rst_no   (hub_rst_n)
  );

  function automatic void check(logic ok, string what);
    if (!ok) begin
      errors++;
      $display("FAIL %0t: %s", $time, what);
    end
  endfunction

  // Bus model
  logic [15:0] mem     [1024];
  logic [15:0] ref_mem [1024];
  logic        strobe_n;
  realtime     t_low = 0;
  realtime     t_high = 0;
  realtime     t_addr = 0;
  realtime     t_data = 0;

  assign strobe_n = rd_n & wr_n;

  // Data is garbage until 22 ns after the read strobe falls, and again after it rises.
  always @(negedge rd_n) data_in = #22ns mem[addr[10:1]];
  always @(posedge rd_n) data_in = 16'hDEAD;

  always @(addr or cs_n) begin
    t_addr = $realtime;
    if (rst_n) check(strobe_n, "address or chip select changed during a strobe");
  end
  always @(data_out or oe) t_data = $realtime;

  always @(negedge strobe_n) begin
    strobes++;
    t_low = $realtime;
    check(ready && usb_rst_n, "access before the chip was ready");
    check(!cs_n, "strobe without chip select");
    check(t_low - t_addr >= 5, "address setup too short");
    check(t_high == 0 || t_low - t_high >= 195, "gap between accesses too short");
    check(rd_n | wr_n, "both strobes low");
    check(oe == ~wr_n, "wrong data direction");
  end

  always @(posedge strobe_n) begin
    if (rst_n && t_low != 0) begin
      t_high = $realtime;
      check(t_high - t_low >= 40, "strobe too short");
    end
  end

  always @(posedge wr_n) begin
    if (rst_n && t_low != 0) begin
      check($realtime - t_data >= 5, "write data setup too short");
      mem[addr[10:1]] = data_out;
      #2ns;
      check(oe && !cs_n, "hold after write too short");
    end
  end

  task automatic access(input logic we, input logic [17:1] a, input logic [15:0] d,
                        output logic [15:0] q);
    @(posedge clk);
    #1ns;
    req = '{req: 1'b1, we: we, addr: a, wdata: d};
    do @(negedge clk); while (!rsp.gnt);
    @(posedge clk);
    #1ns;
    req = '0;
    do @(negedge clk); while (!rsp.rvalid);
    q = rsp.rdata;
  endtask

  initial begin
    logic [15:0] q, d;
    logic [17:1] a;
    logic        we;

    req     = '0;
    data_in = 16'hDEAD;
    foreach (mem[i]) begin
      mem[i]     = 16'(i * 7);
      ref_mem[i] = 16'(i * 7);
    end
    #105ns rst_n = 1'b1;
    check(!usb_rst_n && !hub_rst_n, "chips must start in reset");

    // The first request is made before the chip is ready and must wait.
    access(1'b0, 17'd3, '0, q);
    check(q == ref_mem[3], "first read");

    for (int unsigned i = 0; i < NumAccesses; i++) begin
      a  = 17'($urandom_range(1023));
      d  = 16'($urandom);
      we = 1'($urandom);
      access(we, a, d, q);
      if (we) ref_mem[a[10:1]] = d;
      else check(q == ref_mem[a[10:1]], "read data");
    end
    foreach (mem[i]) check(mem[i] == ref_mem[i], "final memory contents");
    check(strobes == NumAccesses + 1, "number of bus accesses");

    usb_irq = 1'b1;
    repeat (4) @(posedge clk);
    check(irq, "interrupt not passed on");

    if (errors != 0) $fatal(1, "tb_usb_host_if: %0d errors", errors);
    $display("PASS tb_usb_host_if (%0d accesses)", strobes);
    $finish;
  end

  // Watchdog
  initial begin
    #10ms;
    $fatal(1, "tb_usb_host_if: timed out after %0d errors", errors);
  end

endmodule
