// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The copy engine with the data cache, the SDRAM and models of the Ethernet buffers. As in sdram_tb, the
// memory refreshes far more often than it needs to.

module dma_tb #(
  parameter int unsigned CacheBytes = 1024
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,
  input  pano_soc_pkg::ahb_req_t dreq_i,
  output pano_soc_pkg::ahb_rsp_t drsp_o,

  // The CPU's side of the Ethernet buffers. The engine must wait while it is busy.
  input  logic                   rx_busy_i,
  input  logic                   rx_we_i,
  input  logic [11:2]            rx_waddr_i,
  input  logic [31:0]            rx_wdata_i,
  input  logic                   tx_busy_i,
  input  logic [10:2]            tx_raddr_i,
  output logic [31:0]            tx_rdata_o,
  output logic                   cpu_idle_o,
  input  logic                   flush_i,        // empties the cache
  output logic                   flushed_o
);

  pano_soc_pkg::mem_req_t [1:0] mem_req;
  pano_soc_pkg::mem_rsp_t [1:0] mem_rsp;
  pano_g1_pkg::sdram_req_t      sdram;
  logic [63:0]                  sdram_rdata;
  logic                         snoop_valid, snoop_ready;
  logic [24:5]                  snoop_addr;
  logic                         eth_re, eth_we;
  logic [11:2]                  eth_raddr;
  logic [10:2]                  eth_waddr;
  logic [31:0]                  eth_rdata, eth_wdata;
  logic [31:0]                  rx_mem [1024];
  logic [31:0]                  tx_mem [512];

  apb_dma u_dma (
    .clk_i,
    .rst_ni,
    .apb_i,
    .apb_o,
    .irq_o,
    .cpu_idle_i   (cpu_idle_o),
    .snoop_valid_o(snoop_valid),
    .snoop_addr_o (snoop_addr),
    .snoop_ready_i(snoop_ready),
    .eth_re_o     (eth_re),
    .eth_raddr_o  (eth_raddr),
    .eth_rdata_i  (eth_rdata),
    .eth_rbusy_i  (rx_busy_i),
    .eth_we_o     (eth_we),
    .eth_waddr_o  (eth_waddr),
    .eth_wdata_o  (eth_wdata),
    .eth_wbusy_i  (tx_busy_i),
    .mem_req_o    (mem_req[1]),
    .mem_rsp_i    (mem_rsp[1])
  );

  always_ff @(posedge clk_i) begin
    if (rx_we_i) rx_mem[rx_waddr_i] <= rx_wdata_i;
    if (rx_busy_i) begin
      eth_rdata <= ~eth_rdata;       // the CPU reads something else
    end else if (eth_re) begin
      eth_rdata <= rx_mem[eth_raddr];
    end
    if (eth_we) tx_mem[eth_waddr] <= eth_wdata;
  end

  assign tx_rdata_o = tx_mem[tx_raddr_i];

  a_rx_waits: assert property (@(posedge clk_i) disable iff (!rst_ni) rx_busy_i |-> !eth_re);
  a_tx_waits: assert property (@(posedge clk_i) disable iff (!rst_ni) tx_busy_i |-> !eth_we);

  ahb_cache #(
    .SizeBytes(CacheBytes),
    .Writable (1'b1),
    .Snooping (1'b1)
  ) u_dcache (
    .clk_i,
    .rst_ni,
    .hready_i     (drsp_o.ready),
    .req_i        (dreq_i),
    .rsp_o        (drsp_o),
    .flush_i,
    .flushed_o,
    .idle_o       (cpu_idle_o),
    .snoop_valid_i(snoop_valid),
    .snoop_addr_i (snoop_addr),
    .snoop_ready_o(snoop_ready),
    .mem_req_o    (mem_req[0]),
    .mem_rsp_i    (mem_rsp[0])
  );

  sdram_ctrl #(
    .NumPorts     (2),
    .InitCycles   (40),
    .RefreshCycles(57)
  ) u_ctrl (
    .clk_i,
    .rst_ni,
    .req_i        (mem_req),
    .rsp_o        (mem_rsp),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model u_model (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

endmodule
