// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The SPI controller connected to the flash model.

module spi_tb (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   cs_no,
  output logic                   sck_o,
  output logic                   mosi_o,
  output logic                   miso_o
);

  apb_spi u_dut (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .spi_cs_no (cs_no),
    .spi_sck_o (sck_o),
    .spi_mosi_o(mosi_o),
    .spi_miso_i(miso_o)
  );

  spi_flash u_flash (
    .clk_i,
    .cs_ni (cs_no),
    .sck_i (sck_o),
    .mosi_i(mosi_o),
    .miso_o
  );

endmodule
