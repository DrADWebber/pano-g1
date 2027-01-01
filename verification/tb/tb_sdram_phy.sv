// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The SDRAM controller and its pins against the pin-level memory model, at the fastest and the slowest
// timing that the datasheet allows, with short and long wires. The simpler model that the firmware
// simulations use runs alongside and must return the same data in the same clocks.

module tb_sdram_phy;

  timeunit 1ns;
  timeprecision 1ps;

  localparam int unsigned NumPorts  = 3;
  localparam int unsigned Words     = 64 * 1024;
  localparam int unsigned NumChecks = 30_000;   // bytes read back by each port

  logic clk_100 = 1'b0;
  logic clk, clk_24, locked, rst_n;
  logic [1:0] done;
  int unsigned total_errors = 0;

  always #5ns clk_100 = ~clk_100;

  prim_clk_gen u_clk_gen (
    .clk_100_i(clk_100),
    .clk_100_o(),
    .clk_25_o (clk),
    .clk_24_o (clk_24),
    .locked_o (locked)
  );

  prim_rst_sync u_rst_sync (
    .clk_i (clk),
    .rst_ni(locked),
    .rst_no(rst_n)
  );

  for (genvar c = 0; c < 2; c++) begin : gen_corner
    pano_soc_pkg::mem_req_t [NumPorts-1:0] req;
    pano_soc_pkg::mem_rsp_t [NumPorts-1:0] rsp;
    pano_g1_pkg::sdram_req_t               sdram;
    logic [63:0]                           rdata, rdata_model;
    logic                                  ck_p, ck_n, cke, ras_n, cas_n, we_n;
    logic [31:0]                           dq_t;
    logic [3:0]                            dqs_t;
    logic [1:0]                            ba;
    logic [11:0]                           a;
    logic [3:0]                            dm, dqs;
    logic [31:0]                           dq;
    wire  [3:0]                            dqs_io;
    wire  [31:0]                           dq_io;
    logic [NumPorts-1:0]                   port_done;

    sdram_ctrl #(
      .NumPorts  (NumPorts),
      .InitCycles(5_100)
    ) u_ctrl (
      .clk_i        (clk),
      .rst_ni       (rst_n),
      .req_i        (req),
      .rsp_o        (rsp),
      .sdram_o      (sdram),
      .sdram_rdata_i(rdata)
    );

    sdram_phy u_phy (
      .clk_i    (clk),
      .clk_100_i(clk_100),
      .req_i    (sdram),
      .rdata_o  (rdata),
      .ck_p_o   (ck_p),
      .ck_n_o   (ck_n),
      .cke_o    (cke),
      .ras_no   (ras_n),
      .cas_no   (cas_n),
      .we_no    (we_n),
      .ba_o     (ba),
      .a_o      (a),
      .dm_o     (dm),
      .dqs_o    (dqs),
      .dq_o     (dq),
      .dq_t_o   (dq_t),
      .dqs_t_o  (dqs_t),
      .dq_i     (dq_io)
    );

    for (genvar i = 0; i < 32; i++) begin : gen_dq
      assign dq_io[i] = dq_t[i] ? 1'bz : dq[i];
    end
    for (genvar i = 0; i < 4; i++) begin : gen_dqs
      assign dqs_io[i] = dqs_t[i] ? 1'bz : dqs[i];
    end

    lpddr_pins #(
      .AccessTime((c == 0) ? 2.0ns : 6.5ns),
      .BoardDelay((c == 0) ? 0.1ns : 6.0ns),
      .Words     (Words)
    ) u_pins (
      .ck_p_i(ck_p),
      .ck_n_i(ck_n),
      .cke_i (cke),
      .ras_ni(ras_n),
      .cas_ni(cas_n),
      .we_ni (we_n),
      .ba_i  (ba),
      .a_i   (a),
      .dm_i  (dm),
      .dqs_io,
      .dq_io
    );

    sdram_model #(
      .Words(Words)
    ) u_model (
      .clk_i  (clk),
      .req_i  (sdram),
      .rdata_o(rdata_model)
    );

    for (genvar p = 0; p < NumPorts; p++) begin : gen_port
      always @(negedge clk) begin
        if (rst_n && rsp[p].rvalid && rdata !== rdata_model) begin
          total_errors++;
          $error("corner %0d: pins read %h, model %h", c, rdata, rdata_model);
        end
      end

      // Each port owns a part of the memory, keeps a copy of it, and reads back what it wrote.
      // The parts share banks and rows, so the ports keep closing each other's rows.
      initial begin : drive
        logic [7:0]  copy [4096];         // of 512 beats of 8 bytes
        logic        known [4096];
        logic [8:0]  block, beat;
        logic [2:0]  len;
        int unsigned checks, n;
        known        = '{default: 1'b0};
        checks       = 0;
        port_done[p] = 1'b0;
        req[p]       = '0;
        wait (rst_n);
        while (checks < NumChecks) begin
          repeat ($urandom_range(3) == 0 ? $urandom_range(20) : 0) @(posedge clk);
          #1ns;
          len   = 3'((1 << $urandom_range(3)) - 1);
          block = 9'($urandom);
          // Spread the 512 beats over rows and banks: {row, bank, port, column}.
          req[p].addr  = {10'd0, block[8:7], block[6:5], 1'b0, 2'(p), block[4:0]};
          req[p].len   = len;
          req[p].write = $urandom_range(1) == 1;
          req[p].valid = 1'b1;
          req[p].wdata = {$urandom, $urandom};
          req[p].wstrb = ($urandom_range(3) == 0) ? 8'($urandom) : 8'hFF;
          do @(negedge clk); while (!rsp[p].ready);
          @(posedge clk);
          #1ns req[p].valid = 1'b0;
          n = 0;
          while (n < 2 * (32'(req[p].len) + 1)) begin
            @(negedge clk);
            // Beats count up and wrap within the request.
            beat = wrap(block, req[p].len, n);
            if (rsp[p].wready && req[p].write) begin
              for (int unsigned i = 0; i < 8; i++) begin
                if (req[p].wstrb[i]) begin
                  copy[{beat, 3'(i)}]  = req[p].wdata[8*i+:8];
                  known[{beat, 3'(i)}] = 1'b1;
                end
              end
              n++;
              @(posedge clk);
              #1ns;
              req[p].wdata = {$urandom, $urandom};
              req[p].wstrb = ($urandom_range(3) == 0) ? 8'($urandom) : 8'hFF;
            end else if (rsp[p].rvalid && !req[p].write) begin
              for (int unsigned i = 0; i < 8; i++) begin
                if (known[{beat, 3'(i)}]) begin
                  checks++;
                  if (rsp[p].rdata[8*i+:8] !== copy[{beat, 3'(i)}]) begin
                    total_errors++;
                    $error("corner %0d port %0d beat %h byte %0d: %h instead of %h", c, p, beat, i,
                           rsp[p].rdata[8*i+:8], copy[{beat, 3'(i)}]);
                  end
                end
              end
              n++;
              @(posedge clk);
            end
          end
        end
        @(posedge clk);
        #1ns req[p].valid = 1'b0;
        port_done[p] = 1'b1;
      end
    end

    assign done[c] = &port_done;

    // The order of beats within a request: up, wrapping within 16 bytes, then the next 16 bytes.
    function automatic logic [8:0] wrap(logic [8:0] start, logic [2:0] len, int unsigned n);
      logic [2:0] pair;
      pair = 3'(start[3:1] + 3'(n / 2));
      return {start[8:4], (start[3:1] & ~len) | (pair & len), start[0] ^ n[0]};
    endfunction

    final begin
      total_errors += u_pins.errors;
      if (u_pins.reads < 100 || u_pins.writes < 100) $error("too little traffic");
    end
  end

  initial begin
    wait (&done);
    #1us;
    $display("%0d errors, %0d and %0d reads, %0d and %0d writes", total_errors,
             gen_corner[0].u_pins.reads, gen_corner[1].u_pins.reads,
             gen_corner[0].u_pins.writes, gen_corner[1].u_pins.writes);
    if (total_errors + gen_corner[0].u_pins.errors + gen_corner[1].u_pins.errors != 0) begin
      $fatal(1, "FAILED");
    end
    $display("PASSED");
    $finish;
  end

  initial begin
    #5ms;
    $fatal(1, "timeout");
  end

  logic unused;
  assign unused = clk_24;

endmodule
