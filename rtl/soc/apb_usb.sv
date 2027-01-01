// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Lets the CPU reach the ISP1760 USB host controller, and set up the hub behind it.
//
//   0x0 CTRL     0 interrupt enable; 8 the chip is out of reset, 9 it asks for an interrupt
//   0x4 ADDR     17:2 address in the chip. Each access to DATA adds 4
//   0x8 DATA     32 bits of a register or of the chip's memory
//   0xC I2C      the hub's control lines: 0 SCL, 1 SDA, where 1 lets go; 8 SCL and 9 SDA as they are
//
// The chip has a bus of 16 bits, so each access to DATA becomes two, with the lower half first. The
// CPU does not wait for a write, unless it follows another access at once. While the chip is in
// reset, writes are lost and reads give 0.

module apb_usb (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  pano_soc_pkg::apb_req_t apb_i,
  output pano_soc_pkg::apb_rsp_t apb_o,
  output logic                   irq_o,

  // To usb_host_if. The interrupt is as at the pin: active low, the chip's default.
  input  logic                   usb_ready_i,
  output pano_g1_pkg::usb_req_t  usb_req_o,
  input  pano_g1_pkg::usb_rsp_t  usb_rsp_i,
  input  logic                   usb_irq_ni,

  output pano_g1_pkg::pad_out_t  scl_o,
  input  logic                   scl_i,
  output pano_g1_pkg::pad_out_t  sda_o,
  input  logic                   sda_i
);

  logic access, decoded, wr, is_data;

  assign decoded = (apb_i.paddr[11:4] == '0);
  assign access  = apb_i.psel & apb_i.penable;
  assign is_data = decoded & (apb_i.paddr[3:2] == 2'd2);
  assign wr      = access & apb_i.pwrite & decoded;

  ///////////////////////
  // Two 16-bit halves //
  ///////////////////////

  typedef enum logic [2:0] {StIdle, StReqLow, StWaitLow, StReqHigh, StWaitHigh, StDone} state_e;

  state_e      state_q;
  logic        we_q, start, free;
  logic [17:2] addr_q;
  logic [31:0] data_q;

  // Nothing else may change the address while an access runs.
  assign free  = (state_q == StIdle);
  assign start = free & access & is_data & usb_ready_i;

  assign usb_req_o.req   = (state_q == StReqLow) | (state_q == StReqHigh);
  assign usb_req_o.we    = we_q;
  assign usb_req_o.addr  = {addr_q, (state_q == StReqHigh)};
  assign usb_req_o.wdata = (state_q == StReqHigh) ? data_q[31:16] : data_q[15:0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StIdle;
      we_q    <= 1'b0;
      addr_q  <= '0;
      data_q  <= '0;
    end else begin
      if (wr && free && (apb_i.paddr[3:2] == 2'd1)) addr_q <= apb_i.pwdata[17:2];
      unique case (state_q)
        StIdle: begin
          if (start) begin
            state_q <= StReqLow;
            we_q    <= apb_i.pwrite;
            data_q  <= apb_i.pwdata;
          end
        end
        StReqLow: if (usb_rsp_i.gnt) state_q <= StWaitLow;
        StWaitLow: begin
          if (usb_rsp_i.rvalid) begin
            state_q <= StReqHigh;
            if (!we_q) data_q[15:0] <= usb_rsp_i.rdata;
          end
        end
        StReqHigh: if (usb_rsp_i.gnt) state_q <= StWaitHigh;
        StWaitHigh: begin
          if (usb_rsp_i.rvalid) begin
            state_q <= we_q ? StIdle : StDone;
            addr_q  <= addr_q + 16'd1;
            if (!we_q) data_q[31:16] <= usb_rsp_i.rdata;
          end
        end
        default: state_q <= StIdle;      // StDone: the CPU takes the data
      endcase
    end
  end

  ///////////////
  // Registers //
  ///////////////

  logic       irq_en_q, scl_q, sda_q;
  logic [1:0] lines;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      irq_en_q       <= 1'b0;
      {sda_q, scl_q} <= '1;
    end else if (wr) begin
      if (apb_i.paddr[3:2] == 2'd0) irq_en_q <= apb_i.pwdata[0];
      if (apb_i.paddr[3:2] == 2'd3) {sda_q, scl_q} <= apb_i.pwdata[1:0];
    end
  end

  prim_flop_2sync #(
    .Width     (2),
    .ResetValue(2'b11)
  ) u_sync (
    .clk_i,
    .rst_ni,
    .d_i({sda_i, scl_i}),
    .q_o(lines)
  );

  assign scl_o = '{o: 1'b0, oe: ~scl_q};
  assign sda_o = '{o: 1'b0, oe: ~sda_q};
  assign irq_o = irq_en_q & usb_ready_i & ~usb_irq_ni;

  assign apb_o.pslverr = 1'b0;
  always_comb begin
    apb_o.pready = 1'b1;
    apb_o.prdata = '0;
    if (decoded) begin
      unique case (apb_i.paddr[3:2])
        2'd0: apb_o.prdata = {22'd0, ~usb_irq_ni, usb_ready_i, 7'd0, irq_en_q};
        2'd1: begin
          apb_o.pready = free;
          apb_o.prdata = {14'd0, addr_q, 2'd0};
        end
        2'd2: begin
          apb_o.pready = apb_i.pwrite ? free : ((state_q == StDone) | (free & ~usb_ready_i));
          apb_o.prdata = (state_q == StDone) ? data_q : '0;
        end
        default: apb_o.prdata = {22'd0, lines, 6'd0, sda_q, scl_q};
      endcase
    end
  end

  logic unused;
  assign unused = ^{apb_i.paddr[31:12], apb_i.paddr[1:0], apb_i.pstrb};

endmodule
