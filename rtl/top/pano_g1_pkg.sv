// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Types shared between the Pano Logic G1 board wrapper and the user IP.

package pano_g1_pkg;

  // System and pixel clock frequency.
  parameter int unsigned SysClkHz = 25_000_000;

  // One 24-bit pixel.
  typedef struct packed {
    logic [7:0] r;
    logic [7:0] g;
    logic [7:0] b;
  } rgb_t;

  // Pixel request. The matching colour must be returned exactly one clock later.
  typedef struct packed {
    logic       valid;        // x and y are inside the visible area
    logic       frame_start;  // one-cycle pulse at the first visible pixel
    logic [9:0] x;
    logic [9:0] y;
  } vga_req_t;

  // One 16-bit access to the ISP1760 USB host controller. Hold req and the other fields stable
  // until gnt. Every access, read or write, finishes with a one-cycle rvalid.
  typedef struct packed {
    logic        req;
    logic        we;
    logic [17:1] addr;
    logic [15:0] wdata;
  } usb_req_t;

  typedef struct packed {
    logic        gnt;
    logic        rvalid;
    logic [15:0] rdata;
  } usb_rsp_t;

  // Ethernet MII receive signals, in the PHY receive clock domain.
  typedef struct packed {
    logic       dv;
    logic       er;
    logic [3:0] d;
  } mii_rx_t;

  // Ethernet MII transmit signals, in the PHY transmit clock domain.
  typedef struct packed {
    logic       en;
    logic [3:0] d;
  } mii_tx_t;

  // SDRAM controller to its pins, in system clocks. A command is accompanied by its write data one
  // clock later: two clocks of 64 bits. The low half of a word pair goes first.
  typedef struct packed {
    logic        cke;
    logic        ras_n;
    logic        cas_n;
    logic        we_n;
    logic [1:0]  ba;
    logic [11:0] a;
    logic        wvalid;
    logic [63:0] wdata;
    logic [7:0]  wmask;   // 1 leaves the byte as it was
  } sdram_req_t;

  // Clocks from a read command in sdram_req_t to the first of its two clocks of data
  parameter int unsigned SdramReadLatency = 3;

  // Driver side of a bidirectional pin.
  typedef struct packed {
    logic o;
    logic oe;
  } pad_out_t;

  // To the sound codec: the master clock, the bit clock, the channel (0 left) and the data
  typedef struct packed {
    logic mclk;
    logic bclk;
    logic lrc;
    logic data;
  } audio_t;

  // Front panel LED colours, active high.
  typedef struct packed {
    logic r;
    logic g;
    logic b;
  } led_t;

endpackage
