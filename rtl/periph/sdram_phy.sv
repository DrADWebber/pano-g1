// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// SDRAM pins. Turns each system clock into one clock of the memory, with two words of data.
//
// The memory clock runs at 25 MHz, far below its limit of 83 MHz at CAS latency 2. That leaves so much
// room that read data is sampled at a fixed time, without the strobes and without calibration. Every
// pin has registers of its own, clocked at 100 MHz, because some pairs of pins must share a clock. They
// must sit at the pins, so nothing else may use their outputs. "make synth" checks that.
//
// The 100 MHz edges within a system clock:
//
//     0 ns   second word of write data
//    10 ns   command; memory clock and strobe fall; sample the first word of a read
//    20 ns   first word of write data
//    30 ns   memory clock and strobe rise; sample the second word of a read
//
// So the memory has at least 10 ns of setup and hold on everything. A read's first word leaves the memory
// 40 ns after the clock edge that took the command, and is sampled 20 ns after that.

module sdram_phy (
  input  logic                    clk_i,
  input  logic                    clk_100_i,  // in phase with clk_i

  input  pano_g1_pkg::sdram_req_t req_i,
  output logic [63:0]             rdata_o,

  output logic                    ck_p_o,
  output logic                    ck_n_o,
  output logic                    cke_o,
  output logic                    ras_no,
  output logic                    cas_no,
  output logic                    we_no,
  output logic [1:0]              ba_o,
  output logic [11:0]             a_o,
  output logic [3:0]              dm_o,
  output logic [3:0]              dqs_o,
  output logic [31:0]             dq_o,
  output logic [31:0]             dq_t_o,     // 1 releases the pin
  output logic [3:0]              dqs_t_o,
  input  logic [31:0]             dq_i
);

  // Finds where the system clock edges are, by watching a bit that changes at each one. No reset is
  // needed: this settles by itself within two system clocks.
  logic       toggle_q = 1'b0;
  logic [1:0] seen_q = '0;
  logic [3:0] phase_q = 4'b0001;  // one-hot: the time of the next 100 MHz edge, in units of 10 ns

  always_ff @(posedge clk_i) begin
    toggle_q <= ~toggle_q;
  end

  always_ff @(posedge clk_100_i) begin
    seen_q  <= {seen_q[0], toggle_q};
    phase_q <= (seen_q[0] != seen_q[1]) ? 4'b1000 : {phase_q[2:0], phase_q[3]};
  end

  // Outputs
  logic [31:0] second_q;
  logic [3:0]  second_dm_q;

  always_ff @(posedge clk_100_i) begin
    if (phase_q[1]) begin
      cke_o  <= req_i.cke;
      ras_no <= req_i.ras_n;
      cas_no <= req_i.cas_n;
      we_no  <= req_i.we_n;
      ba_o   <= req_i.ba;
      a_o    <= req_i.a;
    end
    if (phase_q[2]) begin
      dq_o        <= req_i.wdata[31:0];
      dm_o        <= req_i.wmask[3:0];
      second_q    <= req_i.wdata[63:32];
      second_dm_q <= req_i.wmask[7:4];
    end else if (phase_q[0]) begin
      dq_o <= second_q;
      dm_o <= second_dm_q;
    end
  end

  // The clock and the strobes are high from 30 ns until 10 ns.
  logic high;
  assign high = phase_q[3] | phase_q[0];

  prim_flop_pad #(
    .Width(2),
    .Init (2'b01)
  ) u_ck (
    .clk_i(clk_100_i),
    .d_i  ({high, ~high}),
    .q_o  ({ck_p_o, ck_n_o})
  );

  prim_flop_pad #(
    .Width(4)
  ) u_dqs (
    .clk_i(clk_100_i),
    .d_i  ({4{high & req_i.wvalid}}),
    .q_o  (dqs_o)
  );

  // The data pins drive from 20 ns before the first strobe until 20 ns after the last.
  logic drive_d, drive_q = 1'b0;

  always_comb begin
    drive_d = drive_q;
    if (phase_q[3]) begin
      drive_d = req_i.wvalid;
    end else if (phase_q[1] && req_i.wvalid) begin
      drive_d = 1'b1;
    end
  end

  always_ff @(posedge clk_100_i) begin
    drive_q <= drive_d;
  end

  prim_flop_pad #(
    .Width(36),
    .Init ('1)
  ) u_release (
    .clk_i(clk_100_i),
    .d_i  ({36{~drive_d}}),
    .q_o  ({dqs_t_o, dq_t_o})
  );

  // Inputs
  logic [31:0] sample_q, first_q;

  always_ff @(posedge clk_100_i) begin
    if (phase_q[1] || phase_q[3]) begin
      sample_q <= dq_i;
    end
    if (phase_q[2]) begin
      first_q <= sample_q;
    end
  end

  always_ff @(posedge clk_i) begin
    rdata_o <= {sample_q, first_q};
  end

endmodule
