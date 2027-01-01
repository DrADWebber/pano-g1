// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The data side of the CPU subsystem without the CPU: demultiplexer, RAM, ROM and APB bridge. The
// ROM holds a different pattern in each word. The APB side is a memory with random wait states, plus an error region at offset 0xF000.

module fabric_tb #(
  parameter int unsigned RamWords = 256,
  parameter int unsigned RomWords = 128
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::ahb_req_t req_i,
  output pano_soc_pkg::ahb_rsp_t rsp_o,
  input  logic [7:0]             apb_waits_i
);

  localparam int unsigned AddrWidth = $clog2(RamWords);
  localparam int unsigned RomAddrWidth = $clog2(RomWords);

  logic                   hready;
  pano_soc_pkg::ahb_req_t ram_req, rom_req, bridge_req;
  pano_soc_pkg::ahb_rsp_t ram_rsp, rom_rsp, bridge_rsp;
  pano_soc_pkg::apb_req_t apb_req;
  pano_soc_pkg::apb_rsp_t apb_rsp;

  ahb_demux #(
    .NumDev(3),
    .Base  ({pano_soc_pkg::ApbBase, pano_soc_pkg::RomBase, pano_soc_pkg::RamBase}),
    .Mask  ({pano_soc_pkg::ApbMask, pano_soc_pkg::RomMask, pano_soc_pkg::RamMask})
  ) u_demux (
    .clk_i,
    .rst_ni,
    .req_i,
    .rsp_o,
    .hready_o (hready),
    .dev_req_o({bridge_req, rom_req, ram_req}),
    .dev_rsp_i({bridge_rsp, rom_rsp, ram_rsp})
  );

  logic                 ram_en;
  logic [3:0]           ram_we;
  logic [AddrWidth-1:0] ram_addr;
  logic [31:0]          ram_wdata, ram_rdata;

  ahb_ram #(
    .Depth(RamWords)
  ) u_ahb_ram (
    .clk_i,
    .rst_ni,
    .hready_i   (hready),
    .req_i      (ram_req),
    .rsp_o      (ram_rsp),
    .ram_req_o  (ram_en),
    .ram_we_o   (ram_we),
    .ram_addr_o (ram_addr),
    .ram_wdata_o(ram_wdata),
    .ram_rdata_i(ram_rdata)
  );

  prim_ram_1r1rw #(
    .Depth(RamWords)
  ) u_ram (
    .clk_i,
    .a_req_i  (1'b0),
    .a_addr_i ('0),
    .a_rdata_o(),
    .b_req_i  (ram_en),
    .b_we_i   (ram_we),
    .b_addr_i (ram_addr),
    .b_wdata_i(ram_wdata),
    .b_rdata_o(ram_rdata)
  );

  logic                    rom_en;
  logic [RomAddrWidth-1:0] rom_addr;
  logic [31:0]             rom_rdata;

  ahb_rom #(
    .Depth(RomWords)
  ) u_ahb_rom (
    .clk_i,
    .rst_ni,
    .hready_i   (hready),
    .req_i      (rom_req),
    .rsp_o      (rom_rsp),
    .rom_req_o  (rom_en),
    .rom_addr_o (rom_addr),
    .rom_rdata_i(rom_rdata)
  );

  always_ff @(posedge clk_i) begin
    if (rom_en) begin
      rom_rdata <= ~(32'(rom_addr) * 32'h9E37_79B1);
    end
  end

  ahb_to_apb u_ahb_to_apb (
    .clk_i,
    .rst_ni,
    .hready_i(hready),
    .req_i   (bridge_req),
    .rsp_o   (bridge_rsp),
    .apb_o   (apb_req),
    .apb_i   (apb_rsp)
  );

  apb_props u_apb_props (
    .clk_i,
    .rst_ni,
    .req_i(apb_req),
    .rsp_i(apb_rsp)
  );

  // APB memory model
  logic [31:0] apb_mem [64];
  logic [7:0]  waits_q;
  logic        apb_error;

  assign apb_error = (apb_req.paddr[15:12] == 4'hF);

  always_ff @(posedge clk_i) begin
    if (!apb_req.penable) begin
      waits_q <= apb_waits_i;
    end else if (waits_q != '0) begin
      waits_q <= waits_q - 8'd1;
    end
    if (apb_req.penable && apb_rsp.pready && apb_req.pwrite && !apb_error) begin
      for (int unsigned i = 0; i < 4; i++) begin
        if (apb_req.pstrb[i]) begin
          apb_mem[apb_req.paddr[7:2]][8*i+:8] <= apb_req.pwdata[8*i+:8];
        end
      end
    end
  end

  assign apb_rsp.pready  = apb_req.penable & (waits_q == '0);
  assign apb_rsp.pslverr = apb_rsp.pready & apb_error;
  // Read data is only valid in the last cycle.
  assign apb_rsp.prdata  = apb_rsp.pready ? apb_mem[apb_req.paddr[7:2]] : 32'hDEAD_BEEF;

endmodule
