// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The SDRAM and its pins as the controller sees them: a command in one clock, two clocks of data later.
// Fast enough to run software from. sdram_props checks the commands, and tb_sdram_phy checks that the
// real pins behave like this.

module sdram_model #(
  parameter int unsigned Words = 8 * 1024 * 1024
) (
  input  logic                    clk_i,
  input  pano_g1_pkg::sdram_req_t req_i,
  output logic [63:0]             rdata_o
);

  localparam int unsigned AddrWidth = $clog2(Words);

  logic [31:0] mem [Words];

  // +sdram=<file.hex> fills the start of the memory, with one word per line.
  initial begin
    string file;
    if ($value$plusargs("sdram=%s", file)) begin
      $readmemh(file, mem);
    end
  end

  function automatic logic [31:0] word(logic [22:0] addr);
    return mem[AddrWidth'(addr)];
  endfunction

  logic [3:0][11:0] row;
  logic [2:0]       cmd;
  logic             write_q, write2_q, read_q, read2_q;
  logic [22:0]      waddr_q, raddr_q;    // in words
  logic [63:0]      rdata_q;

  assign cmd = {req_i.ras_n, req_i.cas_n, req_i.we_n};

  // The second half of a burst wraps within 16 bytes.
  function automatic logic [22:0] next(logic [22:0] addr);
    return addr ^ 23'd2;
  endfunction

  // Not always_ff, because the initial block above also writes to the memory.
  always @(posedge clk_i) begin
    logic [22:0] a;
    if (cmd == 3'b011) begin
      row[req_i.ba] <= req_i.a;
    end
    a = {row[req_i.ba], req_i.ba, req_i.a[8:0]};

    write_q  <= (cmd == 3'b100);
    write2_q <= write_q;
    if (cmd == 3'b100) begin
      waddr_q <= a;
    end else if (write_q) begin
      waddr_q <= next(waddr_q);
    end
    if (write_q || write2_q) begin
      for (int unsigned i = 0; i < 2; i++) begin
        a = waddr_q + 23'(i);
        for (int unsigned k = 0; k < 4; k++) begin
          if (!req_i.wmask[4*i+k]) mem[AddrWidth'(a)][8*k+:8] <= req_i.wdata[32*i+8*k+:8];
        end
      end
    end

    // Data comes SdramReadLatency = 3 clocks after the command.
    read_q  <= (cmd == 3'b101);
    read2_q <= read_q;
    if (cmd == 3'b101) begin
      raddr_q <= {row[req_i.ba], req_i.ba, req_i.a[8:0]};
    end else if (read_q) begin
      raddr_q <= next(raddr_q);
    end
    if (read_q || read2_q) begin
      rdata_q <= {word(raddr_q + 23'd1), word(raddr_q)};
    end else begin
      rdata_q <= 64'hDEAD_BEEF_DEAD_BEEF;
    end
    rdata_o <= rdata_q;
  end

endmodule
