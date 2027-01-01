// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Pin-level model of the MT46H8M32LF. It uses the edges of CK and DQS as the chip does, checks setup and
// hold times, and drives read data for only as long as the datasheet promises. Outside that window the
// data pins carry the inverse of the data.

module lpddr_pins #(
  parameter realtime     AccessTime = 6.5ns,  // tAC, 2.0 to 6.5 ns at CAS latency 2
  parameter realtime     BoardDelay = 0.5ns,  // each way
  parameter int unsigned Words      = 8 * 1024 * 1024
) (
  input  logic        ck_p_i,
  input  logic        ck_n_i,
  input  logic        cke_i,
  input  logic        ras_ni,
  input  logic        cas_ni,
  input  logic        we_ni,
  input  logic [1:0]  ba_i,
  input  logic [11:0] a_i,
  input  logic [3:0]  dm_i,
  inout  wire  [3:0]  dqs_io,
  inout  wire  [31:0] dq_io
);

  timeunit 1ns;
  timeprecision 1ps;

  localparam int unsigned AddrWidth = $clog2(Words);
  localparam realtime     SetupMin = 1.2ns;   // tIS, tDS and their hold times, slow edges
  localparam realtime     HoldMin  = 1.2ns;

  logic [31:0] mem [Words];

  int unsigned errors = 0;
  int unsigned reads = 0;
  int unsigned writes = 0;

  function automatic void problem(string what);
    errors++;
    $error("%0t SDRAM: %s", $realtime, what);
  endfunction

  // Commands
  logic [3:0][11:0] row;
  realtime          cmd_change = 0;
  realtime          ck_rise = 0;
  logic [18:0]      cmd_pins;
  logic             mode_set = 1'b0;  // before this, the pins may do anything
  logic [22:0]      waiting [$];      // addresses of the words that are still to be written

  assign cmd_pins = {cke_i, ras_ni, cas_ni, we_ni, ba_i, a_i, 1'b0};

  always @(cmd_pins) begin
    cmd_change = $realtime;
    if (ck_rise > 0 && $realtime - ck_rise < HoldMin) problem("command hold time");
  end

  always @(posedge ck_p_i) begin
    #0.001ns;
    if (ck_n_i) problem("CK# is not the inverse of CK");
  end

  // Reads. The address of each word goes through a pipeline of half clocks.
  logic [5:0]       rvalid = '0;
  logic [5:0][22:0] raddr;
  logic [31:0]      rd_data = '0;
  logic             rd_drive = 1'b0;
  logic             rd_strobe = 1'b0;

  function automatic logic [22:0] burst_addr(logic [22:0] start, int unsigned n);
    return {start[22:2], start[1:0] + 2'(n)};
  endfunction

  always @(posedge ck_p_i) begin
    logic [22:0] addr;
    ck_rise = $realtime;
    if ($realtime - cmd_change < SetupMin) problem("command setup time");
    rvalid = {1'b0, rvalid[5:1]};
    raddr  = {23'd0, raddr[5:1]};
    if (cke_i) begin
      addr = {row[ba_i], ba_i, a_i[8:0]};
      case ({ras_ni, cas_ni, we_ni})
        3'b000: if (ba_i == 2'd0) mode_set = 1'b1;
        3'b011: row[ba_i] = a_i;
        3'b100: if (mode_set) begin
          // The last two words of the previous burst come with this command and just after it.
          if (waiting.size() > 2) problem("write before the last one finished");
          for (int unsigned i = 0; i < 4; i++) waiting.push_back(burst_addr(addr, i));
          writes++;
        end
        3'b101: if (mode_set) begin
          // CAS latency 2: the first word leaves two clock edges of the same kind, less tAC, from now.
          for (int unsigned i = 0; i < 4; i++) begin
            if (2 + i < 6) begin
              rvalid[2+i] = 1'b1;
              raddr[2+i]  = burst_addr(addr, i);
            end
          end
          reads++;
        end
        default: ;
      endcase
    end
  end

  always @(negedge ck_p_i) begin
    rvalid = {1'b0, rvalid[5:1]};
    raddr  = {23'd0, raddr[5:1]};
  end

  // Data is good from tAC after a clock edge until 2 ns, the least tAC, after the next one.
  always @(posedge ck_p_i or negedge ck_p_i) begin
    #0.001ns;
    rd_data  <= #(1.999ns) ~mem[AddrWidth'(raddr[0])];
    rd_drive <= #(1.999ns) rd_drive | rvalid[0];
    rd_data  <= #(AccessTime) mem[AddrWidth'(raddr[0])];
    rd_drive <= #(AccessTime) rvalid[0];
    rd_strobe <= #(AccessTime) rvalid[0] & ck_p_i;
  end

  wire  [31:0] dq_out;
  wire  [3:0]  dqs_out;
  logic [31:0] dq_in;
  logic [3:0]  dqs_in, dm_in;
  assign #(BoardDelay) dq_out  = rd_data;
  assign #(BoardDelay) dqs_out = {4{rd_strobe}};
  logic drive_late;
  assign #(BoardDelay) drive_late = rd_drive;
  assign dq_io  = drive_late ? dq_out : 'z;
  assign dqs_io = drive_late ? dqs_out : 'z;

  // Writes, one byte lane at a time
  assign dq_in  = dq_io;
  assign dqs_in = dqs_io;
  assign dm_in  = dm_i;

  realtime dq_change = 0;
  realtime strobe = 0;

  always @(dq_in or dm_in) begin
    dq_change = $realtime;
    if (strobe > 0 && !drive_late && $realtime - strobe < HoldMin) problem("write data hold time");
  end

  logic dqs0;
  assign dqs0 = dqs_in[0];

  always @(dqs0) begin
    logic [22:0] waddr;
    // A falling edge before the first word is the preamble.
    if (waiting.size() != 0 && !drive_late && (dqs0 || waiting[0][0])) begin
      waddr  = waiting.pop_front();
      strobe = $realtime;
      if ($realtime - dq_change < SetupMin) problem("write data setup time");
      if (dqs_in != {4{dqs0}}) problem("strobes differ");
      // tDQSS: a rising edge within a quarter clock of the memory clock's
      if (dqs0 && $realtime - ck_rise > 10ns && $realtime - ck_rise < 30ns) problem("strobe time");
      // The bursts here start at even addresses, so odd words come with falling edges.
      if (waddr[0] == dqs0) problem("strobe has the wrong polarity");
      for (int unsigned i = 0; i < 4; i++) begin
        if (!dm_in[i]) mem[AddrWidth'(waddr)][8*i+:8] = dq_in[8*i+:8];
      end
    end
  end

endmodule
