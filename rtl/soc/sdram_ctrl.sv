// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Controller for the 32 MB Mobile DDR SDRAM (MT46H8M32LF), with several ports.
//
// One command per system clock and a memory clock of the same 25 MHz, so 64 bits per clock. Rows stay
// open until another row of the bank is needed. Ports take turns, one request at a time.
//
// The memory starts up again after every reset, and keeps its contents if that was not a power cut.

module sdram_ctrl #(
  parameter int unsigned NumPorts      = 2,
  parameter int unsigned InitCycles    = 5_100,  // at least 200 us
  parameter int unsigned RefreshCycles = 370     // 4096 rows in 64 ms is one per 390
) (
  input  logic                                   clk_i,
  input  logic                                   rst_ni,

  input  pano_soc_pkg::mem_req_t [NumPorts-1:0] req_i,
  output pano_soc_pkg::mem_rsp_t [NumPorts-1:0] rsp_o,

  output pano_g1_pkg::sdram_req_t                sdram_o,
  input  logic [63:0]                            sdram_rdata_i
);

  // {RAS#, CAS#, WE#}
  typedef enum logic [2:0] {
    CmdLoadMode  = 3'b000,
    CmdRefresh   = 3'b001,
    CmdPrecharge = 3'b010,
    CmdActivate  = 3'b011,
    CmdWrite     = 3'b100,
    CmdRead      = 3'b101,
    CmdNop       = 3'b111
  } cmd_e;

  // CAS latency 2, sequential bursts of 4 words
  localparam logic [11:0] ModeReg    = 12'h022;
  // Full array refresh, full drive strength. Selected by bank address 2.
  localparam logic [11:0] ExtModeReg = 12'h000;

  localparam int unsigned PortWidth    = (NumPorts > 1) ? $clog2(NumPorts) : 1;
  localparam int unsigned InitWidth    = $clog2(InitCycles + 1);
  localparam int unsigned RefreshWidth = $clog2(RefreshCycles);

  cmd_e        cmd;
  logic [1:0]  cmd_ba;
  logic [11:0] cmd_a;

  //////////////
  // Start-up //
  //////////////

  logic [InitWidth-1:0] init_q;
  logic                 init_done;

  assign init_done = (init_q == '0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      init_q <= InitWidth'(InitCycles);
    end else if (!init_done) begin
      init_q <= init_q - InitWidth'(1);
    end
  end

  /////////////
  // Refresh //
  /////////////

  logic [RefreshWidth-1:0] refresh_cnt_q;
  logic                    refresh_due_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      refresh_cnt_q <= '0;
      refresh_due_q <= 1'b0;
    end else begin
      if (cmd == CmdRefresh) begin
        refresh_due_q <= 1'b0;
      end
      if (refresh_cnt_q == RefreshWidth'(RefreshCycles - 1)) begin
        refresh_cnt_q <= '0;
        refresh_due_q <= 1'b1;
      end else begin
        refresh_cnt_q <= refresh_cnt_q + RefreshWidth'(1);
      end
    end
  end

  /////////////////
  // Arbitration //
  /////////////////

  logic                        accept, last_issue;
  logic                        cur_valid_q, cur_write_q;
  logic [PortWidth-1:0]        cur_port_q, sel, prio_q;
  logic [11:0]                 cur_row_q;
  logic [1:0]                  cur_bank_q;
  logic [8:1]                  cur_col_q;    // in beats of 8 bytes
  logic [2:0]                  cur_len_q, left_q;
  logic                        any_valid;
  pano_soc_pkg::mem_req_t      sel_req;

  // The port after the last one served comes first.
  always_comb begin
    any_valid = 1'b0;
    sel       = prio_q;
    for (int unsigned i = NumPorts; i > 0; i--) begin
      if (req_i[i-1].valid) begin
        any_valid = 1'b1;
        sel       = PortWidth'(i - 1);
      end
    end
    for (int unsigned i = NumPorts; i > 0; i--) begin
      if (req_i[i-1].valid && (i - 1) >= 32'(prio_q)) begin
        sel = PortWidth'(i - 1);
      end
    end
  end

  logic unused_sel;
  // Loops, because synthesis makes a multiplier and a shifter from an index into a packed array of structs.
  always_comb begin
    sel_req = '0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      if (sel == PortWidth'(i)) sel_req |= req_i[i];
    end
  end
  assign unused_sel = ^{sel_req.valid, sel_req.wdata, sel_req.wstrb};

  assign accept  = any_valid & init_done & ~refresh_due_q & (~cur_valid_q | last_issue);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cur_valid_q <= 1'b0;
      cur_write_q <= 1'b0;
      cur_port_q  <= '0;
      cur_row_q   <= '0;
      cur_bank_q  <= '0;
      cur_col_q   <= '0;
      cur_len_q   <= '0;
      left_q      <= '0;
      prio_q      <= '0;
    end else if (accept) begin
      cur_valid_q <= 1'b1;
      cur_write_q <= sel_req.write;
      cur_port_q  <= sel;
      {cur_row_q, cur_bank_q, cur_col_q} <= sel_req.addr;
      cur_len_q   <= sel_req.len;
      left_q      <= sel_req.len;
      prio_q      <= (32'(sel) == NumPorts - 1) ? '0 : sel + PortWidth'(1);
    end else if (last_issue) begin
      cur_valid_q <= 1'b0;
    end else if (cmd == CmdRead || cmd == CmdWrite) begin
      left_q         <= left_q - 3'd1;
      cur_col_q[4:2] <= (cur_col_q[4:2] & ~cur_len_q) | ((cur_col_q[4:2] + 3'd1) & cur_len_q);
    end
  end

  //////////////
  // Commands //
  //////////////

  logic [3:0]       open_q;
  logic [3:0][11:0] row_q;
  logic             row_hit;
  // Clocks until each kind of command is allowed again. At 40 ns per clock, one is enough for tRP,
  // tRCD, tRRD and tWR, and two for tRAS, tRC and tRFC.
  logic [1:0]       wait_read_q, wait_write_q, wait_pre_q;
  logic             wait_act_q;

  assign row_hit    = open_q[cur_bank_q] & (row_q[cur_bank_q] == cur_row_q);
  assign last_issue = (cmd == CmdRead || cmd == CmdWrite) & (left_q == '0);

  always_comb begin
    cmd    = CmdNop;
    cmd_ba = cur_bank_q;
    cmd_a  = {3'b000, cur_col_q, 1'b0};
    if (!init_done) begin
      unique case (init_q)
        InitWidth'(20): begin
          cmd   = CmdPrecharge;
          cmd_a = 12'h400;
        end
        InitWidth'(16), InitWidth'(12): cmd = CmdRefresh;
        InitWidth'(8): begin
          cmd    = CmdLoadMode;
          cmd_ba = 2'd0;
          cmd_a  = ModeReg;
        end
        InitWidth'(4): begin
          cmd    = CmdLoadMode;
          cmd_ba = 2'd2;
          cmd_a  = ExtModeReg;
        end
        default: ;
      endcase
    end else if (cur_valid_q) begin
      if (row_hit) begin
        if (cur_write_q && wait_write_q == '0) begin
          cmd = CmdWrite;
        end else if (!cur_write_q && wait_read_q == '0) begin
          cmd = CmdRead;
        end
      end else if (open_q[cur_bank_q]) begin
        cmd_a = '0;
        if (wait_pre_q == '0) begin
          cmd = CmdPrecharge;
        end
      end else begin
        cmd_a = cur_row_q;
        if (!wait_act_q) begin
          cmd = CmdActivate;
        end
      end
    end else if (refresh_due_q) begin
      cmd_a = 12'h400;  // all banks
      if (open_q != '0) begin
        if (wait_pre_q == '0) begin
          cmd = CmdPrecharge;
        end
      end else if (!wait_act_q) begin
        cmd = CmdRefresh;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      open_q       <= '0;
      row_q        <= '0;
      wait_read_q  <= '0;
      wait_write_q <= '0;
      wait_pre_q   <= '0;
      wait_act_q   <= 1'b0;
    end else begin
      wait_read_q  <= (wait_read_q == '0) ? '0 : wait_read_q - 2'd1;
      wait_write_q <= (wait_write_q == '0) ? '0 : wait_write_q - 2'd1;
      wait_pre_q   <= (wait_pre_q == '0) ? '0 : wait_pre_q - 2'd1;
      wait_act_q   <= 1'b0;
      unique case (cmd)
        CmdActivate: begin
          open_q[cur_bank_q] <= 1'b1;
          row_q[cur_bank_q]  <= cur_row_q;
          wait_pre_q         <= 2'd1;
        end
        CmdPrecharge: begin
          if (cmd_a[10]) begin
            open_q <= '0;
          end else begin
            open_q[cur_bank_q] <= 1'b0;
          end
        end
        CmdRefresh: wait_act_q <= 1'b1;
        CmdRead: begin
          wait_read_q  <= 2'd1;
          wait_write_q <= 2'd2;  // until the memory has stopped driving the data pins
          wait_pre_q   <= 2'd1;
        end
        CmdWrite: begin
          wait_write_q <= 2'd1;
          wait_read_q  <= 2'd3;  // burst, then tWTR
          wait_pre_q   <= 2'd3;  // burst, then tWR
        end
        default: ;
      endcase
    end
  end

  //////////
  // Data //
  //////////

  logic                                      wfirst_q, wsecond_q;
  logic [PortWidth-1:0]                      wport_q;
  logic [pano_g1_pkg::SdramReadLatency+1:0]  rvalid_q;
  logic [pano_g1_pkg::SdramReadLatency+1:0][PortWidth-1:0] rport_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wfirst_q  <= 1'b0;
      wsecond_q <= 1'b0;
      wport_q   <= '0;
      rvalid_q  <= '0;
      rport_q   <= '0;
    end else begin
      wfirst_q  <= (cmd == CmdWrite);
      wsecond_q <= wfirst_q;
      if (cmd == CmdWrite) begin
        wport_q <= cur_port_q;
      end
      rvalid_q  <= {rvalid_q[$high(rvalid_q)-1:0], cmd == CmdRead};
      rport_q   <= {rport_q[$high(rport_q)-1:0], cur_port_q};
    end
  end

  logic                 wready, rvalid;
  logic [PortWidth-1:0] rport;

  assign wready = wfirst_q | wsecond_q;

  always_comb begin
    rvalid = rvalid_q[pano_g1_pkg::SdramReadLatency];
    rport  = rport_q[pano_g1_pkg::SdramReadLatency];
    if (rvalid_q[pano_g1_pkg::SdramReadLatency+1]) begin
      rvalid = 1'b1;
      rport  = rport_q[pano_g1_pkg::SdramReadLatency+1];
    end
  end

  for (genvar i = 0; i < NumPorts; i++) begin : gen_rsp
    assign rsp_o[i] = '{
      ready:  accept & (sel == PortWidth'(i)),
      wready: wready & (wport_q == PortWidth'(i)),
      rvalid: rvalid & (rport == PortWidth'(i)),
      rdata:  sdram_rdata_i
    };
  end

  logic [63:0] wdata;
  logic [7:0]  wstrb;

  always_comb begin
    wdata = '0;
    wstrb = '0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      if (wport_q == PortWidth'(i)) begin
        wdata |= req_i[i].wdata;
        wstrb |= req_i[i].wstrb;
      end
    end
  end

  //////////////////////
  // Output registers //
  //////////////////////

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      sdram_o        <= '0;
      sdram_o.cke    <= 1'b1;
      {sdram_o.ras_n, sdram_o.cas_n, sdram_o.we_n} <= CmdNop;
      sdram_o.wmask  <= '1;
    end else begin
      sdram_o.cke    <= 1'b1;
      {sdram_o.ras_n, sdram_o.cas_n, sdram_o.we_n} <= cmd;
      sdram_o.ba     <= cmd_ba;
      sdram_o.a      <= cmd_a;
      sdram_o.wvalid <= wready;
      sdram_o.wdata  <= wdata;
      sdram_o.wmask  <= ~wstrb;
    end
  end

endmodule
