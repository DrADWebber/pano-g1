// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The CPU's two ways to the SDRAM, without the CPU: the instruction and data caches, sharing a
// controller with another user that checks its own data. The memory starts up quickly here, and refreshes
// far more often than it needs to, so that refreshes meet every other event.

module sdram_tb #(
  parameter int unsigned CacheBytes = 1024
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  pano_soc_pkg::ahb_req_t ireq_i,
  output pano_soc_pkg::ahb_rsp_t irsp_o,
  input  pano_soc_pkg::ahb_req_t dreq_i,
  output pano_soc_pkg::ahb_rsp_t drsp_o,
  input  logic                   flush_i,
  input  logic                   busy_i,     // the other user is at work
  input  logic                   swap_i,     // it and the instruction cache change ports
  output logic                   flushed_o,
  output logic                   idle_o,
  output logic                   fill_o,     // the instruction cache gets a line
  output logic                   dfill_o     // the data cache gets a line
);

  pano_soc_pkg::mem_req_t [2:0] mem_req;
  pano_soc_pkg::mem_rsp_t [2:0] mem_rsp;
  pano_g1_pkg::sdram_req_t      sdram;
  logic [63:0]                  sdram_rdata;

  pano_soc_pkg::mem_req_t code_req, other_req;
  pano_soc_pkg::mem_rsp_t code_rsp, other_rsp;

  assign mem_req[1] = swap_i ? code_req : other_req;
  assign mem_req[2] = swap_i ? other_req : code_req;
  assign code_rsp   = swap_i ? mem_rsp[1] : mem_rsp[2];
  assign other_rsp  = swap_i ? mem_rsp[2] : mem_rsp[1];

  assign fill_o  = code_req.valid & code_rsp.ready;
  assign dfill_o = mem_req[0].valid & ~mem_req[0].write & mem_rsp[0].ready;

  ahb_cache #(
    .SizeBytes(CacheBytes)
  ) u_icache (
    .clk_i,
    .rst_ni,
    .hready_i (irsp_o.ready),
    .req_i    (ireq_i),
    .rsp_o    (irsp_o),
    .flush_i,
    .flushed_o,
    .idle_o   (),
    .snoop_valid_i(1'b0),
    .snoop_addr_i ('0),
    .snoop_ready_o(),
    .mem_req_o(code_req),
    .mem_rsp_i(code_rsp)
  );

  ahb_cache #(
    .SizeBytes(CacheBytes),
    .Writable (1'b1)
  ) u_dcache (
    .clk_i,
    .rst_ni,
    .hready_i (drsp_o.ready),
    .req_i    (dreq_i),
    .rsp_o    (drsp_o),
    .flush_i  (1'b0),
    .flushed_o(),
    .idle_o,
    .snoop_valid_i(1'b0),
    .snoop_addr_i ('0),
    .snoop_ready_o(),
    .mem_req_o(mem_req[0]),
    .mem_rsp_i(mem_rsp[0])
  );

  // Bursts of every length from 8 to 16 MB: each is written and then read back.
  logic        valid_q, write_q;
  logic [24:3] addr_q;
  logic [2:0]  len_q;
  logic [63:0] wdata_q;
  int unsigned beats_q;              // of this burst, still to move
  logic [63:0] written [$];

  assign other_req = '{
    valid: valid_q,
    write: write_q,
    addr:  addr_q,
    len:   len_q,
    wdata: wdata_q,
    wstrb: '1
  };

  // Not always_ff, because of the queue.
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      valid_q <= 1'b0;
      write_q <= 1'b0;
      addr_q  <= '0;
      len_q   <= '0;
      wdata_q <= '0;
      beats_q <= 0;
      written.delete();
    end else begin
      if (valid_q && other_rsp.ready) valid_q <= 1'b0;
      if (other_rsp.wready) begin
        written.push_back(wdata_q);
        wdata_q <= {$urandom, $urandom};
        beats_q <= beats_q - 1;
      end
      if (other_rsp.rvalid) begin
        logic [63:0] want;
        want = written.pop_front();
        a_other_data: assert (other_rsp.rdata == want);
        beats_q <= beats_q - 1;
      end
      if (!valid_q && beats_q == 0 && (busy_i || write_q)) begin
        logic [2:0] len;
        len     = write_q ? len_q : 3'((1 << $urandom_range(3)) - 1);
        valid_q <= 1'b1;
        write_q <= ~write_q;
        len_q   <= len;
        beats_q <= 2 * (32'(len) + 1);
        if (!write_q) addr_q <= {2'b01, 20'($urandom)};
      end
    end
  end

  sdram_ctrl #(
    .NumPorts     (3),
    .InitCycles   (40),
    .RefreshCycles(57)
  ) u_ctrl (
    .clk_i,
    .rst_ni,
    .req_i        (mem_req),
    .rsp_o        (mem_rsp),
    .sdram_o      (sdram),
    .sdram_rdata_i(sdram_rdata)
  );

  sdram_model u_model (
    .clk_i,
    .req_i  (sdram),
    .rdata_o(sdram_rdata)
  );

endmodule
