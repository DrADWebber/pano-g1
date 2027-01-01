// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Bus bridge to the ISP1760 USB host controller, plus resets for it and the USB2513 hub.
//
// This only performs 16-bit register and memory accesses. A USB host stack is still needed on
// top. The hub must also be configured over I2C before it attaches.
//
// Timing (ISP1760 datasheet rev 4, sections 14.1.1 to 14.1.4) is deliberately relaxed. The limits
// that matter are 22 ns read data delay, 17 ns write pulse, and 195 ns between accesses to the EHCI
// operational registers. After writing the memory address register, wait 90 ns before reading
// memory; the gap between accesses here already covers that.

module usb_host_if #(
  parameter int unsigned StrobeCycles   = 3,
  parameter int unsigned RecoverCycles  = 4,
  parameter int unsigned RstHoldCycles  = 25_000,
  parameter int unsigned RstWaitCycles  = 25_000
) (
  input  logic                  clk_i,
  input  logic                  rst_ni,

  // User side
  output logic                  ready_o,
  input  pano_g1_pkg::usb_req_t req_i,
  output pano_g1_pkg::usb_rsp_t rsp_o,
  output logic                  irq_o,

  // ISP1760 pins
  output logic                  usb_rst_no,
  output logic                  usb_cs_no,
  output logic                  usb_rd_no,
  output logic                  usb_wr_no,
  output logic [17:1]           usb_addr_o,
  output logic [15:0]           usb_data_o,
  output logic                  usb_data_oe_o,
  input  logic [15:0]           usb_data_i,
  input  logic                  usb_irq_i,

  // USB2513 hub pins
  output logic                  hub_rst_no
);

  localparam int unsigned MaxCycles = (StrobeCycles > RecoverCycles) ? StrobeCycles : RecoverCycles;
  localparam int unsigned CntWidth  = $clog2(MaxCycles + 1);

  typedef enum logic [2:0] {
    StIdle,
    StSetup,
    StStrobe,
    StHold,
    StRecover
  } state_e;

  state_e              state_q, state_d;
  logic [CntWidth-1:0] cnt_q, cnt_d;
  logic                we_q, we_d;
  logic [17:1]         addr_q, addr_d;
  logic [15:0]         wdata_q, wdata_d;
  logic [15:0]         rdata_q, rdata_d;
  logic                rvalid_q, rvalid_d;
  logic                gnt;

  // Pin controls come straight from flops so that they cannot glitch.
  logic cs_nq, cs_nd;
  logic rd_nq, rd_nd;
  logic wr_nq, wr_nd;
  logic oe_q, oe_d;

  // Both chips share one reset sequence.
  logic chip_rst_n;

  periph_rst_seq #(
    .HoldCycles(RstHoldCycles),
    .WaitCycles(RstWaitCycles)
  ) u_rst_seq (
    .clk_i,
    .rst_ni,
    .chip_rst_no(chip_rst_n),
    .ready_o
  );

  assign usb_rst_no = chip_rst_n;
  assign hub_rst_no = chip_rst_n;

  always_comb begin
    state_d  = state_q;
    cnt_d    = cnt_q;
    we_d     = we_q;
    addr_d   = addr_q;
    wdata_d  = wdata_q;
    rdata_d  = rdata_q;
    rvalid_d = 1'b0;
    gnt      = 1'b0;
    cs_nd    = cs_nq;
    rd_nd    = 1'b1;
    wr_nd    = 1'b1;
    oe_d     = oe_q;

    unique case (state_q)
      StIdle: begin
        cs_nd = 1'b1;
        oe_d  = 1'b0;
        if (req_i.req && ready_o) begin
          gnt     = 1'b1;
          we_d    = req_i.we;
          addr_d  = req_i.addr;
          wdata_d = req_i.wdata;
          cs_nd   = 1'b0;
          oe_d    = req_i.we;
          state_d = StSetup;
        end
      end

      // Address, chip select and write data are on the pins for one cycle before the strobe.
      StSetup: begin
        rd_nd   = we_q;
        wr_nd   = ~we_q;
        cnt_d   = CntWidth'(StrobeCycles - 1);
        state_d = StStrobe;
      end

      StStrobe: begin
        if (cnt_q == '0) begin
          rdata_d = usb_data_i;
          state_d = StHold;
        end else begin
          rd_nd = we_q;
          wr_nd = ~we_q;
          cnt_d = cnt_q - CntWidth'(1);
        end
      end

      // The strobe is now high. Hold everything else for one more cycle.
      StHold: begin
        cs_nd    = 1'b1;
        oe_d     = 1'b0;
        rvalid_d = 1'b1;
        cnt_d    = CntWidth'(RecoverCycles - 1);
        state_d  = StRecover;
      end

      StRecover: begin
        if (cnt_q == '0) begin
          state_d = StIdle;
        end else begin
          cnt_d = cnt_q - CntWidth'(1);
        end
      end

      default: begin
        state_d = StIdle;
      end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q  <= StIdle;
      cnt_q    <= '0;
      we_q     <= 1'b0;
      addr_q   <= '0;
      wdata_q  <= '0;
      rdata_q  <= '0;
      rvalid_q <= 1'b0;
      cs_nq    <= 1'b1;
      rd_nq    <= 1'b1;
      wr_nq    <= 1'b1;
      oe_q     <= 1'b0;
    end else begin
      state_q  <= state_d;
      cnt_q    <= cnt_d;
      we_q     <= we_d;
      addr_q   <= addr_d;
      wdata_q  <= wdata_d;
      rdata_q  <= rdata_d;
      rvalid_q <= rvalid_d;
      cs_nq    <= cs_nd;
      rd_nq    <= rd_nd;
      wr_nq    <= wr_nd;
      oe_q     <= oe_d;
    end
  end

  assign rsp_o.gnt    = gnt;
  assign rsp_o.rvalid = rvalid_q;
  assign rsp_o.rdata  = rdata_q;

  assign usb_cs_no     = cs_nq;
  assign usb_rd_no     = rd_nq;
  assign usb_wr_no     = wr_nq;
  assign usb_addr_o    = addr_q;
  assign usb_data_o    = wdata_q;
  assign usb_data_oe_o = oe_q;

  // The polarity of this pin is set by an ISP1760 register, so it is passed on unchanged.
  prim_flop_2sync #(
    .Width(1)
  ) u_irq_sync (
    .clk_i,
    .rst_ni,
    .d_i   (usb_irq_i),
    .q_o   (irq_o)
  );

endmodule
