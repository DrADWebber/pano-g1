// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Bus types and address map of the CPU subsystem.

package pano_soc_pkg;

  // AHB-Lite transfer types
  parameter logic [1:0] HtransIdle   = 2'b00;
  parameter logic [1:0] HtransNonseq = 2'b10;

  // AHB-Lite, manager to subordinate. Bursts and protection are not used.
  typedef struct packed {
    logic [31:0] addr;
    logic        write;
    logic [1:0]  trans;
    logic [2:0]  size;
    logic [31:0] wdata;
  } ahb_req_t;

  // AHB-Lite, subordinate to manager
  typedef struct packed {
    logic        ready;
    logic        resp;
    logic [31:0] rdata;
  } ahb_rsp_t;

  // APB4, requester to completer
  typedef struct packed {
    logic        psel;
    logic        penable;
    logic        pwrite;
    logic [3:0]  pstrb;
    logic [31:0] paddr;
    logic [31:0] pwdata;
  } apb_req_t;

  // APB4, completer to requester
  typedef struct packed {
    logic        pready;
    logic        pslverr;
    logic [31:0] prdata;
  } apb_rsp_t;

  // SDRAM port. A request is for (len + 1) blocks of 16 bytes, and len + 1 must be a power of two. It
  // starts at addr and wraps within its own size, in beats of 8 bytes. Hold the request until ready.
  // Write data must be valid from then on, and moves to the next beat at each wready.
  typedef struct packed {
    logic        valid;
    logic        write;
    logic [24:3] addr;
    logic [2:0]  len;
    logic [63:0] wdata;
    logic [7:0]  wstrb;
  } mem_req_t;

  // Read data comes in the order of the requests, and cannot be held back.
  typedef struct packed {
    logic        ready;
    logic        wready;
    logic        rvalid;
    logic [63:0] rdata;
  } mem_rsp_t;

  // Address map. Each region is selected by (addr & mask) == base.
  parameter logic [31:0] RamBase = 32'h0000_0000;
  parameter logic [31:0] RamMask = 32'hF000_0000;
  parameter logic [31:0] RomBase = 32'h1000_0000;
  parameter logic [31:0] RomMask = 32'hF000_0000;
  parameter logic [31:0] ApbBase = 32'h4000_0000;
  parameter logic [31:0] ApbMask = 32'hFFFF_0000;

  parameter logic [31:0] SdramBase = 32'h8000_0000;
  parameter logic [31:0] SdramMask = 32'hFE00_0000;

  // Each APB device has 4 KB, in this order from 0x4000_0000.
  typedef enum int unsigned {
    ApbUart     = 0,
    ApbTimer    = 1,
    ApbGpio     = 2,
    ApbSpi      = 3,
    ApbWdt      = 4,
    ApbEth      = 5,
    ApbEthRxBuf = 6,
    ApbEthTxBuf = 7,
    ApbDma      = 8,
    ApbDisp     = 9,
    ApbMachine  = 10,
    ApbAudio    = 11,
    ApbUsb      = 12
  } apb_dev_e;
  parameter int unsigned NumApbDev = 13;

  // The emulated machine that this design contains
  typedef enum logic [7:0] {
    MachineNone = 8'd0,
    MachineLynx = 8'd1,
    MachineC64  = 8'd2,
    MachineNes  = 8'd3,
    MachineSms  = 8'd4,
    MachineZx   = 8'd5
  } machine_e;

  // Byte lanes used by a transfer of the given size and address
  function automatic logic [3:0] size_to_strb(logic [2:0] size, logic [1:0] offset);
    unique case (size)
      3'd0:    return 4'b0001 << offset;
      3'd1:    return 4'b0011 << {offset[1], 1'b0};
      default: return 4'b1111;
    endcase
  endfunction

endpackage
