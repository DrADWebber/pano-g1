// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Ethernet constants and the frame check sequence.

package eth_pkg;

  parameter int unsigned MinFrame = 60;    // bytes, without the frame check sequence
  parameter int unsigned MaxFrame = 1514;
  parameter int unsigned FcsBytes = 4;

  // Frames start at this byte of a buffer, so that the IP header is on a word boundary.
  parameter int unsigned FrameOffset = 2;

  // The CRC register after a good frame and its check sequence
  parameter logic [31:0] CrcResidue = 32'hDEBB_20E3;

  // CRC-32, least significant bit first, over one MII nibble
  function automatic logic [31:0] crc_next(logic [31:0] crc, logic [3:0] data);
    logic [31:0] c;
    c = crc;
    for (int unsigned i = 0; i < 4; i++) begin
      c = {1'b0, c[31:1]} ^ (32'hEDB8_8320 & {32{c[0] ^ data[i]}});
    end
    return c;
  endfunction

endpackage
