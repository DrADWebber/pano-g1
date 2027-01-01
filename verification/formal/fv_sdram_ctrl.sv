// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The SDRAM controller keeps the memory's rules, does every request once, in order and at the right address,
// and never leaves a port waiting. Data goes to and comes from the right port at the right time. Together with
// a memory that keeps its data, this means that every read gets what was last written.
//
// Starting up and the time between refreshes are shorter than in our design.

module fv_sdram_ctrl #(
  parameter int unsigned NumPorts      = 3,
  parameter int unsigned InitCycles    = 24,
  parameter int unsigned RefreshCycles = 48,
  parameter int unsigned Part          = 0      // what to prove: 0 rules, 1 requests, 2 data, 3 waiting times
) (
  input logic                                  clk_i,
  input pano_soc_pkg::mem_req_t [NumPorts-1:0] req_i,
  input logic                   [63:0]         rdata_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::mem_rsp_t [NumPorts-1:0] rsp;
  pano_g1_pkg::sdram_req_t               pins;

  sdram_ctrl #(
    .NumPorts     (NumPorts),
    .InitCycles   (InitCycles),
    .RefreshCycles(RefreshCycles)
  ) dut (
    .clk_i,
    .rst_ni       (rst_n),
    .req_i,
    .rsp_o        (rsp),
    .sdram_o      (pins),
    .sdram_rdata_i(rdata_i)
  );

  typedef enum logic [2:0] {
    LoadMode, Refresh, Precharge, Activate, Write, Read, Stop, Nop
  } cmd_e;

  cmd_e cmd;
  assign cmd = cmd_e'({pins.ras_n, pins.cas_n, pins.we_n});

  //////////////////////
  // The memory rules //
  //////////////////////

  // Clocks since each kind of command, up to 7. Our own record, not the controller's.
  logic [2:0]       since_ref, since_mode, since_rd, since_wr;
  logic [3:0][2:0]  since_act;
  logic [3:0]       open;
  logic [3:0][11:0] row;
  logic [1:0]       refreshes;
  logic             mode_set, ext_set, pre_all;
  logic [6:0]       gap;                // since the last refresh

  function automatic logic [2:0] more(logic [2:0] n);
    return (n == 3'd7) ? n : n + 3'd1;
  endfunction

  always @(posedge clk_i) begin
    if (!rst_n) begin
      {since_ref, since_mode, since_rd, since_wr} <= '1;
      since_act <= '1;
      open      <= '0;
      refreshes <= '0;
      {mode_set, ext_set, pre_all} <= '0;
      gap       <= '0;
    end else begin
      since_ref  <= (cmd == Refresh) ? 3'd1 : more(since_ref);
      since_mode <= (cmd == LoadMode) ? 3'd1 : more(since_mode);
      since_rd   <= (cmd == Read) ? 3'd1 : more(since_rd);
      since_wr   <= (cmd == Write) ? 3'd1 : more(since_wr);
      for (int i = 0; i < 4; i++) since_act[i] <= more(since_act[i]);
      gap <= (cmd == Refresh || !ext_set) ? 7'd0 : gap + 7'd1;
      unique case (cmd)
        Refresh: if (refreshes != 2'd3) refreshes <= refreshes + 2'd1;
        LoadMode: if (pins.ba == 2'd0) mode_set <= 1'b1; else ext_set <= 1'b1;
        Activate: begin
          open[pins.ba]      <= 1'b1;
          row[pins.ba]       <= pins.a;
          since_act[pins.ba] <= 3'd1;
        end
        Precharge: begin
          if (pins.a[10]) begin
            open    <= '0;
            pre_all <= 1'b1;
          end else begin
            open[pins.ba] <= 1'b0;
          end
        end
        default: ;
      endcase
    end
  end

  logic data_cmd;
  assign data_cmd = (cmd == Read) || (cmd == Write);

  always @(posedge clk_i) begin
    if (rst_n) begin
      Cke_A:  assert (Part != 0 || (pins.cke && cmd != Stop));
      if (cmd != Nop) begin
        First_A: assert (Part != 0 || (pre_all || (cmd == Precharge && pins.a[10])));
        Tmrd_A:  assert (Part != 0 || (since_mode >= 3'd2));
        Trfc_A:  assert (Part != 0 || (since_ref >= 3'd2));
      end
      if (cmd == LoadMode) begin
        Mode_A: assert (Part != 0 || (open == '0 && ((pins.ba == 2'd0 && pins.a == 12'h022) ||
                                       (pins.ba == 2'd2 && pins.a == 12'h000))));
      end
      if (cmd == Activate) begin
        Ready_A:  assert (Part != 0 || (refreshes >= 2'd2 && mode_set && ext_set));
        Closed_A: assert (Part != 0 || (!open[pins.ba] && since_act[pins.ba] >= 3'd2));
      end
      if (cmd == Refresh) AllClosed_A: assert (Part != 0 || (open == '0));
      if (cmd == Precharge) begin
        Twr_A: assert (Part != 0 || (since_wr >= 3'd4 && since_rd >= 3'd2));
      end
      if (data_cmd) begin
        Open_A: assert (Part != 0 || (open[pins.ba] && !pins.a[10] && !pins.a[0]));
        Trcd_A: assert (Part != 0 || (since_act[pins.ba] >= 3'd1));
        Tccd_A: assert (Part != 0 || (since_rd >= 3'd2 && since_wr >= 3'd2));
      end
      if (cmd == Read)  Twtr_A: assert (Part != 0 || (since_wr >= 3'd4));
      if (cmd == Write) Turn_A: assert (Part != 0 || (since_rd >= 3'd3));
      WData_A: assert (Part != 0 || (pins.wvalid == (since_wr == 3'd1 || since_wr == 3'd2)));
      // The longest request takes 16 clocks, and it can start just before a refresh is due.
      Refresh_A: assert (Part != 3 || (gap <= 7'(RefreshCycles + 32)));
    end
  end

  for (genvar i = 0; i < 4; i++) begin : gen_banks
    always @(posedge clk_i) begin
      if (rst_n && cmd == Precharge && (pins.a[10] || pins.ba == 2'(i))) begin
        Tras_A: assert (Part != 0 || (since_act[i] >= 3'd2));
      end
    end
  end

  //////////////
  // Requests //
  //////////////

  logic [NumPorts-1:0]    ready, valid;
  logic                   accept;
  logic                   busy, write;     // the request that is being done
  logic [$clog2(NumPorts)-1:0] port;
  logic [24:3]            addr;
  logic [2:0]             len, done;
  pano_soc_pkg::mem_req_t taken;

  for (genvar i = 0; i < NumPorts; i++) begin : gen_ports
    assign ready[i] = rsp[i].ready;
    assign valid[i] = req_i[i].valid;
    // Sizes are powers of two.
    always_comb assume (req_i[i].len inside {3'd0, 3'd1, 3'd3, 3'd7});
    always @(posedge clk_i) begin
      if (rst_n) begin
        Asked_A: assert (Part != 1 || (!ready[i] || valid[i]));
        ReadData_A: assert (Part != 1 || (rsp[i].rdata == rdata_i));
      end
    end
  end

  assign accept = (ready != '0);

  logic pending;                 // a request was accepted, but is not yet the one at the pins

  // The same, one clock later, as the commands are at the pins
  logic                   busy_p, write_p;
  logic [$clog2(NumPorts)-1:0] port_p;
  logic [24:3]            addr_p;
  logic [2:0]             len_p, done_p;
  logic                   is_last;
  logic [24:4]            block;

  assign block   = {addr_p[24:7], (addr_p[6:4] & ~len_p) | ((addr_p[6:4] + done_p) & len_p)};
  assign is_last = data_cmd & (done_p == len_p);

  always_comb begin
    taken = '0;
    for (int i = 0; i < NumPorts; i++) if (ready[i]) taken |= req_i[i];
  end

  always @(posedge clk_i) begin
    if (!rst_n) begin
      busy   <= 1'b0;
      busy_p <= 1'b0;
      done   <= '0;
      done_p <= '0;
    end else begin
      if (accept) begin
        busy  <= 1'b1;
        write <= taken.write;
        addr  <= taken.addr;
        len   <= taken.len;
        for (int i = 0; i < NumPorts; i++) if (ready[i]) port <= $clog2(NumPorts)'(i);
      end else if (is_last && !pending) begin
        busy <= 1'b0;
      end
      if (is_last || !busy_p) begin
        busy_p  <= pending;
        write_p <= write;
        addr_p  <= addr;
        len_p   <= len;
        port_p  <= port;
        done_p  <= '0;
      end else if (data_cmd) begin
        done_p <= done_p + 3'd1;
      end
    end
  end

  always @(posedge clk_i) begin
    if (!rst_n) pending <= 1'b0;
    else pending <= accept | (pending & busy_p & ~is_last);
  end

  // Turns: how many others were served while a port was waiting
  logic [NumPorts-1:0][2:0] others;
  logic [6:0]               waiting;

  always @(posedge clk_i) begin
    if (!rst_n) begin
      others  <= '0;
      waiting <= '0;
    end else begin
      for (int i = 0; i < NumPorts; i++) begin
        if (ready[i] || !valid[i]) others[i] <= '0;
        else if (accept) others[i] <= others[i] + 3'd1;
      end
      waiting <= (accept || valid == '0 || !ext_set) ? 7'd0 : waiting + 7'd1;
    end
  end

  always @(posedge clk_i) begin
    if (rst_n) begin
      OneAtATime_A: assert (Part != 1 || ($onehot0(ready)));
      if (accept) NotLost_A: assert (Part != 1 || (!pending || is_last || !busy_p));
      if (data_cmd) begin
        // A block of 16 bytes, starting with the beat that was asked for
        Right_A: assert (Part != 1 || (busy_p && (cmd == Write) == write_p &&
                         {row[pins.ba], pins.ba, pins.a[8:2]} == block && pins.a[1] == addr_p[3]));
      end
      Progress_A: assert (Part != 3 || (waiting < 7'd48));
    end
  end

  for (genvar i = 0; i < NumPorts; i++) begin : gen_fair
    always @(posedge clk_i) if (rst_n) Fair_A: assert (Part != 3 || (others[i] < 3'(NumPorts)));
  end

  //////////
  // Data //
  //////////

  // Write data leaves for the pins in the clock in which the port sees wready.
  logic [NumPorts-1:0]         wready, rvalid;
  logic [63:0]                 wdata;       // of the port that saw wready in the last clock
  logic [7:0]                  wstrb;
  logic [$clog2(NumPorts)-1:0] wport, rport [5];
  logic [4:0]                  reads;       // read commands of the last clocks

  for (genvar i = 0; i < NumPorts; i++) begin : gen_data
    assign wready[i] = rsp[i].wready;
    assign rvalid[i] = rsp[i].rvalid;
  end

  always @(posedge clk_i) begin
    wdata <= '0;
    wstrb <= '0;
    for (int i = 0; i < NumPorts; i++) begin
      if (wready[i]) begin
        wdata <= req_i[i].wdata;
        wstrb <= req_i[i].wstrb;
      end
    end
    reads    <= rst_n ? {reads[3:0], cmd == Read} : '0;
    rport[0] <= port_p;
    for (int i = 1; i < 5; i++) rport[i] <= rport[i-1];
    if (cmd == Write) wport <= port_p;
  end

  // Reads: SdramReadLatency clocks after the command at the pins, and the clock after that
  logic r_first, r_second;
  assign r_first  = reads[pano_g1_pkg::SdramReadLatency-1];
  assign r_second = reads[pano_g1_pkg::SdramReadLatency];

  always @(posedge clk_i) begin
    if (rst_n) begin
      Reader_A: assert (Part != 2 || ($onehot0(rvalid) && (rvalid != '0) == (r_first || r_second)));
      if (r_first)       First_R_A:  assert (Part != 2 || (rvalid[rport[pano_g1_pkg::SdramReadLatency-1]]));
      else if (r_second) Second_R_A: assert (Part != 2 || (rvalid[rport[pano_g1_pkg::SdramReadLatency]]));
      // Writes: in the clock of the command at the pins, and the clock after that
      Writer_A: assert (Part != 2 || ($onehot0(wready) && (wready != '0) == (cmd == Write || since_wr == 3'd1)));
      if (cmd == Write)           First_W_A:  assert (Part != 2 || (wready[port_p]));
      else if (since_wr == 3'd1)  Second_W_A: assert (Part != 2 || (wready[wport]));
      if (pins.wvalid) WrData_A: assert (Part != 2 || (pins.wmask == ~wstrb && pins.wdata == wdata));
      AllOpen_C:   cover (open == '1);
      WriteRead_C: cover (cmd == Read && since_wr == 3'd4);
      Refresh_C:   cover (cmd == Refresh && ext_set);
      Long_C:      cover (cmd == Read && len_p == 3'd7 && done_p == 3'd7);
    end
  end

endmodule
