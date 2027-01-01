// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Take the places of eth_rx and eth_tx in the proof of the crossings. They do anything that the proofs of the
// real ones allow, with frames that are much shorter than real ones.

module eth_rx #(
  parameter int unsigned BufWords   = 512,
  localparam int unsigned WordWidth = $clog2(BufWords)
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  pano_g1_pkg::mii_rx_t mii_i,
  input  logic                 enable_i,
  input  logic                 promiscuous_i,
  input  logic [47:0]          mac_i,
  input  logic [1:0]           full_i,
  output logic                 done_o,
  output logic                 done_idx_o,
  output logic [10:0]          done_len_o,
  output logic                 bad_o,
  output logic                 drop_o,
  output logic                 ram_we_o,
  output logic [WordWidth:0]   ram_addr_o,
  output logic [31:0]          ram_wdata_o
);

  // mii_i.dv starts a frame, .er ends one, and the data bits say how.
  logic       in_frame, store_q, buf_q;
  logic [2:0] cnt_q;
  assign bad_o       = 1'b0;
  assign ram_wdata_o = '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {in_frame, store_q, buf_q, done_o, done_idx_o, drop_o, ram_we_o} <= '0;
      cnt_q      <= '0;
      done_len_o <= '0;
      ram_addr_o <= '0;
    end else begin
      done_o   <= 1'b0;
      drop_o   <= 1'b0;
      ram_we_o <= 1'b0;
      if (!in_frame && mii_i.dv && enable_i) begin
        in_frame <= 1'b1;
        cnt_q    <= '0;
        store_q  <= ~full_i[buf_q];
      end else if (in_frame) begin
        if (cnt_q != '1) cnt_q <= cnt_q + 3'd1;
        ram_we_o   <= store_q & mii_i.d[0];
        ram_addr_o <= {buf_q, mac_i[WordWidth-1:0]};
        if (mii_i.er && cnt_q == '1) begin
          in_frame <= 1'b0;
          done_o   <= store_q & mii_i.d[1];
          drop_o   <= ~store_q & mii_i.d[1];
          if (store_q && mii_i.d[1]) begin
            done_idx_o <= buf_q;
            done_len_o <= mac_i[10:0];
            buf_q      <= ~buf_q;
          end
        end
      end
    end
  end

endmodule

module eth_tx #(
  parameter int unsigned BufWords    = 512,
  localparam int unsigned AddrWidth  = $clog2(BufWords)
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  output pano_g1_pkg::mii_tx_t mii_o,
  input  logic                 start_i,
  input  logic [10:0]          len_i,
  output logic                 done_o,
  output logic [AddrWidth-1:0] ram_addr_o,
  input  logic [31:0]          ram_rdata_i
);

  logic       active_q;
  logic [2:0] cnt_q;
  assign mii_o.en   = active_q;
  assign mii_o.d    = '0;
  assign ram_addr_o = '0;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q <= 1'b0;
      done_o   <= 1'b0;
      cnt_q    <= '0;
    end else begin
      done_o <= 1'b0;
      cnt_q  <= cnt_q + 3'd1;
      if (start_i) begin
        active_q <= 1'b1;
        cnt_q    <= '0;
      end else if (active_q && cnt_q == '1) begin
        active_q <= 1'b0;
        done_o   <= 1'b1;
      end
    end
  end

endmodule
