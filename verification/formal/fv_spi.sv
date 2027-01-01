// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Every byte written to the SPI controller arrives at a device, and every byte that the device answers can be
// read, in order, in all four modes. The device samples and shifts at the clock edges that the mode says. The
// proof follows one byte, which stands for all of them. The three fastest clocks stand for the others.

module fv_spi (
  input logic                   clk_i,
  input pano_soc_pkg::apb_req_t apb_i,
  input logic [7:0]             answer_i
);

  logic rst_n = 1'b0;
  always @(posedge clk_i) rst_n <= 1'b1;

  pano_soc_pkg::apb_req_t apb;
  pano_soc_pkg::apb_rsp_t rsp;
  logic                   cs_n, sck, mosi, miso;
  logic                   cpol, cpha;           // these never change
  logic [1:0]             speed;
  logic [2:0]             which;
  logic [1:0]             setup;
  logic                   started;

  // First set the speed, then the mode. After that, only the data register is used.
  assign started = (setup == 2'd3);
  always_comb begin
    apb = apb_i;
    apb.paddr = 32'h08;
    if (!started) begin
      apb.psel    = 1'b1;
      apb.penable = 1'b1;
      apb.pwrite  = 1'b1;
      apb.pstrb   = 4'hF;
      apb.paddr   = (setup == 2'd0) ? 32'h0C : 32'h00;
      apb.pwdata  = (setup == 2'd0) ? {31'd0, speed[1]} :
                                      {25'd0, 1'b1, 2'd0, cpol, cpha, 1'b0, speed[0] & ~speed[1]};
    end
  end

  apb_spi dut (
    .clk_i,
    .rst_ni    (rst_n),
    .apb_i     (apb),
    .apb_o     (rsp),
    .spi_cs_no (cs_n),
    .spi_sck_o (sck),
    .spi_mosi_o(mosi),
    .spi_miso_i(miso)
  );

  ////////////////
  // The device //
  ////////////////

  logic       sck_q, edges, sample, shift, load, byte_done;
  logic [7:0] in, out, out_q, answer, answer_q;
  logic [2:0] count;                            // bits of this byte so far

  // The first edge of each pair leaves the idle level.
  assign edges     = started & (sck != sck_q);
  assign sample    = edges & ((sck != cpol) ^ cpha);
  assign shift     = edges & ~sample;
  assign load      = (shift & (count == 3'd0)) | ~started;
  assign answer    = load ? answer_i : answer_q;
  assign out       = load ? answer_i : shift ? {out_q[6:0], 1'b0} : out_q;
  assign miso      = out[7];
  assign byte_done = sample & (count == 3'd7);

  // What the CPU does, from the outside: a status register that says full or empty is not needed, because the
  // counters tell.
  logic       wr, rd;
  logic [2:0] written, moved, taken;            // bytes so far, modulo 8. At most 5 + 4 are on their way
  logic [7:0] tx_byte, rx_byte;
  logic       tx_known, rx_known;
  assign wr = started & apb.psel & apb.penable & apb.pwrite & apb.pstrb[0] & ~dut.tx_full;
  assign rd = started & apb.psel & apb.penable & ~apb.pwrite & ~dut.rx_empty;

  always @(posedge clk_i) begin
    {cpol, cpha, speed, which} <= {cpol, cpha, speed, which};
    sck_q    <= started ? sck : cpol;
    out_q    <= out;
    answer_q <= answer;
    if (!rst_n) begin
      setup    <= 2'd0;
      count    <= 3'd0;
      written  <= 3'd0;
      moved    <= 3'd0;
      taken    <= 3'd0;
      tx_known <= 1'b0;
      rx_known <= 1'b0;
    end else begin
      if (!started) setup <= setup + 2'd1;
      if (wr) begin
        written <= written + 3'd1;
        if (written == which) begin
          tx_known <= 1'b1;
          tx_byte  <= apb.pwdata[7:0];
        end
      end
      if (sample) begin
        in    <= {in[6:0], mosi};
        count <= count + 3'd1;
      end
      if (byte_done) begin
        moved <= moved + 3'd1;
        if (moved == which) begin
          Sent_A: assert (tx_known && {in[6:0], mosi} == tx_byte);
          tx_known <= 1'b0;
          rx_known <= 1'b1;
          rx_byte  <= answer;
        end
      end
      if (rd) begin
        taken <= taken + 3'd1;
        if (taken == which) begin
          Received_A: assert (rx_known && rsp.prdata[7:0] == rx_byte);
          rx_known <= 1'b0;
        end
      end
      Both_C: cover (rd && taken == which && which == 3'd1 && rx_byte == 8'h5A);
    end
  end

endmodule
