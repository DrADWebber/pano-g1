// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Top level of the SystemVerilog UVM test of the UART.

module tb_uart_uvm;

  import uvm_pkg::*;
  import uart_uvm_pkg::*;

  logic clk = 1'b0;
  always #20ns clk = ~clk;

  apb_if u_if (.clk_i(clk));

  apb_uart u_dut (
    .clk_i (clk),
    .rst_ni(u_if.rst_n),
    .apb_i (u_if.req),
    .apb_o (u_if.rsp),
    .irq_o (u_if.irq),
    .rx_i  (1'b1),
    .tx_o  ()
  );

  initial begin
    u_if.rst_n = 1'b1;
    #1ns u_if.rst_n = 1'b0;
    #200ns u_if.rst_n = 1'b1;
  end

  initial begin
    uvm_config_db#(virtual apb_if)::set(null, "*", "vif", u_if);
    run_test("uart_loopback_test");
  end

  initial begin
    #50ms $fatal(1, "timeout");
  end

endmodule
