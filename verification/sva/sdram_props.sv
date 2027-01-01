// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The SDRAM's command rules, from the MT46H8M32LF datasheet, at one command per 40 ns. Bound to
// sdram_ctrl. It keeps its own record of the banks instead of using the controller's.

module sdram_props #(
  parameter int unsigned MinInitClocks = 5000,   // 200 us
  parameter int unsigned MaxRefreshGap = 9 * 390 // eight refreshes may be postponed
) (
  input logic                    clk_i,
  input logic                    rst_ni,
  input pano_g1_pkg::sdram_req_t sdram_i
);

  typedef enum logic [2:0] {
    LoadMode, Refresh, Precharge, Activate, Write, Read, Stop, Nop
  } cmd_e;

  cmd_e cmd;
  assign cmd = cmd_e'({sdram_i.ras_n, sdram_i.cas_n, sdram_i.we_n});

  logic armed = 1'b0;
  always @(posedge clk_i) begin
    if (!rst_ni) armed <= 1'b1;
  end

  // Clocks since each event, up to a limit that is longer than any rule needs
  int unsigned since_reset, since_refresh, since_mode, since_read, since_write, since_precharge;
  int unsigned since_act [4];
  int unsigned refreshes;
  logic [3:0]  open;
  logic        mode_set, ext_mode_set, precharged;

  function automatic int unsigned more(int unsigned n);
    return (n == 1_000_000) ? n : n + 1;
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      since_reset     <= 0;
      since_refresh   <= 1000;
      since_mode      <= 1000;
      since_read      <= 1000;
      since_write     <= 1000;
      since_precharge <= 1000;
      since_act       <= '{default: 1000};
      refreshes       <= 0;
      open            <= '0;
      mode_set        <= 1'b0;
      ext_mode_set    <= 1'b0;
      precharged      <= 1'b0;
    end else begin
      since_reset     <= more(since_reset);
      since_refresh   <= (cmd == Refresh) ? 1 : more(since_refresh);
      since_mode      <= (cmd == LoadMode) ? 1 : more(since_mode);
      since_read      <= (cmd == Read) ? 1 : more(since_read);
      since_write     <= (cmd == Write) ? 1 : more(since_write);
      since_precharge <= (cmd == Precharge) ? 1 : more(since_precharge);
      for (int i = 0; i < 4; i++) begin
        since_act[i] <= more(since_act[i]);
      end
      if (cmd == Refresh) refreshes <= refreshes + 1;
      if (cmd == LoadMode && sdram_i.ba == 2'd0) mode_set <= 1'b1;
      if (cmd == LoadMode && sdram_i.ba == 2'd2) ext_mode_set <= 1'b1;
      if (cmd == Activate) begin
        open[sdram_i.ba]      <= 1'b1;
        since_act[sdram_i.ba] <= 1;
      end
      if (cmd == Precharge) begin
        if (sdram_i.a[10]) begin
          open       <= '0;
          precharged <= 1'b1;
        end else begin
          open[sdram_i.ba] <= 1'b0;
        end
      end
    end
  end

  logic data_cmd, any_cmd;
  assign data_cmd = (cmd == Read) || (cmd == Write);
  assign any_cmd  = (cmd != Nop);

  default clocking cb @(posedge clk_i); endclocking
  default disable iff (!rst_ni || !armed);

  // Start-up
  a_cke:       assert property (sdram_i.cke);
  a_no_stop:   assert property (cmd != Stop);
  a_init_wait: assert property (any_cmd |-> since_reset >= MinInitClocks);
  a_first_pre: assert property (any_cmd && !precharged |-> cmd == Precharge && sdram_i.a[10]);
  a_init_done: assert property (cmd == Activate |-> refreshes >= 2 && mode_set && ext_mode_set);
  a_mode:      assert property (cmd == LoadMode && sdram_i.ba == 2'd0 |-> sdram_i.a == 12'h022);
  a_ext_mode:  assert property (cmd == LoadMode |-> open == '0 && !sdram_i.ba[0]);

  // Bank state
  a_act_closed: assert property (cmd == Activate |-> !open[sdram_i.ba]);
  a_data_open:  assert property (data_cmd |-> open[sdram_i.ba]);
  a_ref_closed: assert property (cmd == Refresh |-> open == '0);
  a_no_auto:    assert property (data_cmd |-> !sdram_i.a[10] && !sdram_i.a[0]);

  // Times. One clock is 40 ns.
  a_tmrd: assert property (any_cmd |-> since_mode >= 2);
  a_trfc: assert property (any_cmd |-> since_refresh >= 2);                               // 72 ns
  a_trc:  assert property (cmd == Activate |-> since_act[sdram_i.ba] >= 2);               // 60 ns
  a_tras: assert property (cmd == Precharge && !sdram_i.a[10] |->                           // 42 ns
      since_act[sdram_i.ba] >= 2);
  a_tras_all: assert property (cmd == Precharge && sdram_i.a[10] |->
      since_act[0] >= 2 && since_act[1] >= 2 && since_act[2] >= 2 && since_act[3] >= 2);
  for (genvar i = 0; i < 4; i++) begin : gen_bank
    a_tras_max: assert property (open[i] |-> since_act[i] < 1750);                         // 70 us
  end
  a_tccd: assert property (data_cmd |-> since_read >= 2 && since_write >= 2);
  a_twr:  assert property (cmd == Precharge |-> since_write >= 4);
  a_twtr: assert property (cmd == Read |-> since_write >= 4);
  a_turn: assert property (cmd == Write |-> since_read >= 3);
  a_trtp: assert property (cmd == Precharge |-> since_read >= 2);
  a_refresh: assert property (ext_mode_set |-> since_refresh < MaxRefreshGap);

  // Write data follows its command by one clock, and never comes without one.
  a_wdata: assert property (sdram_i.wvalid == (since_write == 1 || since_write == 2));

  // Everything that the controller is meant to do does happen.
  c_read_read:   cover property (cmd == Read ##2 cmd == Read);
  c_write_write: cover property (cmd == Write ##2 cmd == Write);
  c_read_write:  cover property (cmd == Read ##3 cmd == Write);
  c_write_read:  cover property (cmd == Write ##4 cmd == Read);
  c_all_open:    cover property (open == '1);

endmodule
