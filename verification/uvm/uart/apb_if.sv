// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// APB pins and the UART's outputs, for the UVM testbench.

interface apb_if (
  input logic clk_i
);
  logic                   rst_n;
  pano_soc_pkg::apb_req_t req;
  pano_soc_pkg::apb_rsp_t rsp;
  logic                   irq;
endinterface
