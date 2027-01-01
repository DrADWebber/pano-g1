// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// AHB-Lite to APB4 bridge. Read data is registered, so an access with no APB wait states takes
// three data phase cycles.

module ahb_to_apb (
  input  logic                   clk_i,
  input  logic                   rst_ni,

  input  logic                   hready_i,
  input  pano_soc_pkg::ahb_req_t req_i,
  output pano_soc_pkg::ahb_rsp_t rsp_o,

  output pano_soc_pkg::apb_req_t apb_o,
  input  pano_soc_pkg::apb_rsp_t apb_i
);

  typedef enum logic [2:0] {
    StIdle,
    StSetup,
    StAccess,
    StDone,
    StError,     // first cycle of an AHB error response
    StErrorLast
  } state_e;

  state_e      state_q, state_d;
  logic        accept;
  logic [31:0] addr_q, rdata_q;
  logic [3:0]  strb_q;
  logic        write_q;

  assign accept = hready_i & req_i.trans[1];

  always_comb begin
    state_d = state_q;
    unique case (state_q)
      StIdle, StDone, StErrorLast: state_d = accept ? StSetup : StIdle;
      StSetup:                     state_d = StAccess;
      StAccess: begin
        if (apb_i.pready) begin
          state_d = apb_i.pslverr ? StError : StDone;
        end
      end
      StError:                     state_d = StErrorLast;
      default:                     state_d = StIdle;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= StIdle;
      addr_q  <= '0;
      strb_q  <= '0;
      write_q <= 1'b0;
      rdata_q <= '0;
    end else begin
      state_q <= state_d;
      if (accept) begin
        addr_q  <= req_i.addr;
        write_q <= req_i.write;
        strb_q  <= req_i.write ? pano_soc_pkg::size_to_strb(req_i.size, req_i.addr[1:0]) : '0;
      end
      if (state_q == StAccess && apb_i.pready) begin
        rdata_q <= apb_i.prdata;
      end
    end
  end

  assign apb_o.psel    = (state_q == StSetup) || (state_q == StAccess);
  assign apb_o.penable = (state_q == StAccess);
  assign apb_o.pwrite  = write_q;
  assign apb_o.pstrb   = strb_q;
  assign apb_o.paddr   = {addr_q[31:2], 2'b00};
  assign apb_o.pwdata  = req_i.wdata;  // AHB holds this until the access ends

  assign rsp_o.ready = (state_q == StIdle) || (state_q == StDone) || (state_q == StErrorLast);
  assign rsp_o.resp  = (state_q == StError) || (state_q == StErrorLast);
  assign rsp_o.rdata = rdata_q;

  logic unused_req;
  assign unused_req = ^{req_i.trans[0], addr_q[1:0]};

endmodule
