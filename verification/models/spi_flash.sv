// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Simulation model of the M25P80 1 MB SPI flash.
//
// Like the real chip it only clears bits when programming, wraps within a 256-byte page, needs a
// write enable before every change, and ignores everything except a status read while it is busy.
// Erase and program take time. Cutting the power during one leaves the affected bytes half done.
//
// +flash=<file> loads the contents. +flash_save=<file> writes them back at the end of the
// simulation. +sector=<bytes> makes the erase sectors smaller than 64 KB, for shorter tests.

module spi_flash #(
  parameter int unsigned EraseClocks   = 5000,
  parameter int unsigned ProgramClocks = 100
) (
  input  logic clk_i,    // only times the erase and program operations
  input  logic cs_ni,
  input  logic sck_i,
  input  logic mosi_i,
  output logic miso_o
);

  localparam int unsigned Bytes = 1 << 20;

  localparam logic [7:0] CmdWriteStatus  = 8'h01;
  localparam logic [7:0] CmdProgram      = 8'h02;
  localparam logic [7:0] CmdRead         = 8'h03;
  localparam logic [7:0] CmdWriteDisable = 8'h04;
  localparam logic [7:0] CmdReadStatus   = 8'h05;
  localparam logic [7:0] CmdWriteEnable  = 8'h06;
  localparam logic [7:0] CmdFastRead     = 8'h0B;
  localparam logic [7:0] CmdReadId       = 8'h9F;
  localparam logic [7:0] CmdWake         = 8'hAB;
  localparam logic [7:0] CmdSleep        = 8'hB9;
  localparam logic [7:0] CmdEraseChip    = 8'hC7;
  localparam logic [7:0] CmdEraseSector  = 8'hD8;

  logic [7:0]  mem [Bytes] /* verilator public_flat_rw */;

  // Command decoding, clocked by the SPI pins
  int unsigned bits;
  logic [7:0]  shift, cmd, data_out;
  logic [23:0] addr;
  logic [7:0]  page [256];
  logic        page_used [256];
  logic        write_enable;
  logic [2:0]  protect;
  logic        asleep;
  logic        ignored;            // this command arrived while busy or asleep
  int unsigned erases /* verilator public_flat_rd */;
  int unsigned programs /* verilator public_flat_rd */;

  // An operation runs from op_request changing until op_done matches it.
  logic        op_request, op_done;
  logic        op_erase;
  logic [19:0] op_first;
  logic [7:0]  op_data [256];      // for programming: 1 bits are left alone
  int unsigned op_bytes;
  int unsigned op_clocks;
  int unsigned sector_bytes;
  logic        busy;

  assign busy = (op_request != op_done);

  initial begin
    int    fd, n;
    string file;
    for (int unsigned i = 0; i < Bytes; i++) mem[i] = 8'hFF;
    if ($value$plusargs("flash=%s", file)) begin
      fd = $fopen(file, "rb");
      if (fd == 0) $fatal(1, "cannot open %s", file);
      n = $fread(mem, fd);
      $fclose(fd);
      if (n <= 0) $fatal(1, "cannot read %s", file);
    end
    if (!$value$plusargs("sector=%d", sector_bytes)) sector_bytes = 65536;
    bits         = 0;
    write_enable = 1'b0;
    protect      = '0;
    asleep       = 1'b0;
    ignored      = 1'b0;
    erases       = 0;
    programs     = 0;
    op_request   = 1'b0;
    op_done      = 1'b0;
    op_clocks    = 0;
    miso_o       = 1'b1;
    data_out     = '1;
  end

  // Block protection covers the top of the chip: 1/16, 1/8, 1/4, 1/2 or all of it.
  function automatic logic is_protected(logic [19:0] a);
    unique case (protect)
      3'd0:    return 1'b0;
      3'd1:    return a >= 20'hF0000;
      3'd2:    return a >= 20'hE0000;
      3'd3:    return a >= 20'hC0000;
      3'd4:    return a >= 20'h80000;
      default: return 1'b1;
    endcase
  endfunction

  always @(posedge sck_i or posedge cs_ni) begin
    if (cs_ni) begin
      if (bits != 0 && bits % 8 == 0 && !ignored) begin
        finish_command(bits / 8);
      end
      bits     = 0;
      ignored  = 1'b0;
      data_out = '1;
    end else begin
      shift = {shift[6:0], mosi_i};
      bits  = bits + 1;
      if (bits % 8 == 0) begin
        next_byte(bits / 8);
      end
    end
  end

  always @(negedge sck_i or posedge cs_ni) begin
    miso_o = cs_ni ? 1'b1 : data_out[7 - (bits % 8)];
  end

  task automatic next_byte(int unsigned count);
    if (count == 1) begin
      cmd     = shift;
      ignored = (busy && cmd != CmdReadStatus) || (asleep && cmd != CmdWake);
      for (int unsigned i = 0; i < 256; i++) page_used[i] = 1'b0;
    end else if (count <= 4) begin
      addr = {addr[15:0], shift};
    end
    data_out = '1;
    if (!ignored) begin
      unique case (cmd)
        CmdReadStatus: data_out = {3'b000, protect, write_enable, busy};
        CmdReadId:     data_out = (count == 1) ? 8'h20 : (count == 2) ? 8'h20 :
                                  (count == 3) ? 8'h14 : 8'h00;
        CmdWake:       data_out = 8'h13;
        CmdRead:       if (count >= 4) data_out = mem[20'(addr[19:0] + 20'(count - 4))];
        CmdFastRead:   if (count >= 5) data_out = mem[20'(addr[19:0] + 20'(count - 5))];
        CmdProgram: begin
          if (count > 4) begin
            page[8'(addr[7:0] + 8'(count - 5))]      = shift;
            page_used[8'(addr[7:0] + 8'(count - 5))] = 1'b1;
          end
        end
        default: ;
      endcase
    end
  endtask

  task automatic finish_command(int unsigned count);
    unique case (cmd)
      CmdWriteEnable:  write_enable = 1'b1;
      CmdWriteDisable: write_enable = 1'b0;
      CmdSleep:        asleep = 1'b1;
      CmdWake:         asleep = 1'b0;
      CmdWriteStatus: begin
        if (write_enable && count == 2) begin
          protect      = shift[4:2];
          write_enable = 1'b0;
        end
      end
      CmdProgram: begin
        if (write_enable && count > 4 && !is_protected(addr[19:0])) begin
          programs++;
          start(1'b0, {addr[19:8], 8'h00}, 256);
        end
        write_enable = 1'b0;
      end
      CmdEraseSector: begin
        if (write_enable && count == 4 && !is_protected(addr[19:0])) begin
          erases++;
          start(1'b1, addr[19:0] & ~20'(sector_bytes - 1), sector_bytes);
        end
        write_enable = 1'b0;
      end
      CmdEraseChip: begin
        if (write_enable && count == 1 && protect == '0) begin
          erases++;
          start(1'b1, '0, Bytes);
        end
        write_enable = 1'b0;
      end
      default: ;
    endcase
  endtask

  task automatic start(logic erase, logic [19:0] first, int unsigned count);
    op_erase   = erase;
    op_first   = first;
    op_bytes   = count;
    for (int unsigned i = 0; i < 256; i++) op_data[i] = page_used[i] ? page[i] : 8'hFF;
    op_request = ~op_request;
  endtask

  // Applies the operation. A partial one only changes some of the bits that it should.
  task automatic apply(logic partial);
    logic [19:0] a;
    logic [7:0]  luck;
    for (int unsigned i = 0; i < op_bytes; i++) begin
      a    = op_first + 20'(i);
      luck = partial ? 8'($urandom) : 8'hFF;
      if (op_erase) begin
        mem[a] = mem[a] | luck;
      end else begin
        mem[a] = mem[a] & (op_data[i] | ~luck);
      end
    end
  endtask

  always @(posedge clk_i) begin
    if (busy) begin
      op_clocks = op_clocks + 1;
      if (op_clocks >= (op_erase ? EraseClocks : ProgramClocks)) begin
        apply(1'b0);
        op_clocks = 0;
        op_done   = op_request;
      end
    end
  end

  final begin
    int    fd;
    string file;
    if (busy) apply(1'b1);
    if ($value$plusargs("flash_save=%s", file)) begin
      fd = $fopen(file, "wb");
      for (int unsigned i = 0; i < Bytes; i += 4) begin
        $fwrite(fd, "%u", {mem[i+3], mem[i+2], mem[i+1], mem[i]});
      end
      $fclose(fd);
    end
  end

endmodule
