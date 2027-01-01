// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// SystemVerilog UVM test of the UART in loopback mode: an APB agent, a scoreboard and random
// register sequences. The pyuvm environment covers the serial pins and frame errors.

package uart_uvm_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  localparam bit [11:0] AddrData = 12'h00;
  localparam bit [11:0] AddrIer  = 12'h04;
  localparam bit [11:0] AddrFcr  = 12'h08;
  localparam bit [11:0] AddrLcr  = 12'h0C;
  localparam bit [11:0] AddrMcr  = 12'h10;
  localparam bit [11:0] AddrLsr  = 12'h14;
  localparam bit [11:0] AddrScr  = 12'h1C;
  localparam bit [11:0] AddrDlf  = 12'hC0;

  class apb_item extends uvm_sequence_item;
    rand bit        write;
    rand bit [11:0] addr;
    rand bit [31:0] data;

    `uvm_object_utils_begin(apb_item)
      `uvm_field_int(write, UVM_DEFAULT)
      `uvm_field_int(addr, UVM_DEFAULT)
      `uvm_field_int(data, UVM_DEFAULT)
    `uvm_object_utils_end

    function new(string name = "apb_item");
      super.new(name);
    endfunction
  endclass

  class apb_driver extends uvm_driver #(apb_item);
    `uvm_component_utils(apb_driver)
    virtual apb_if vif;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif)) begin
        `uvm_fatal("NOVIF", "no virtual interface")
      end
    endfunction

    task run_phase(uvm_phase phase);
      vif.req = '0;
      @(negedge vif.rst_n);
      @(posedge vif.rst_n);
      forever begin
        seq_item_port.get_next_item(req);
        @(negedge vif.clk_i);
        vif.req.psel    = 1'b1;
        vif.req.penable = 1'b0;
        vif.req.pwrite  = req.write;
        vif.req.pstrb   = req.write ? 4'hF : 4'h0;
        vif.req.paddr   = 32'(req.addr);
        vif.req.pwdata  = req.data;
        @(negedge vif.clk_i);
        vif.req.penable = 1'b1;
        #1;
        while (!vif.rsp.pready) begin
          @(negedge vif.clk_i);
          #1;
        end
        if (!req.write) req.data = vif.rsp.prdata;
        @(negedge vif.clk_i);
        vif.req = '0;
        seq_item_port.item_done();
      end
    endtask
  endclass

  class apb_monitor extends uvm_monitor;
    `uvm_component_utils(apb_monitor)
    virtual apb_if vif;
    uvm_analysis_port #(apb_item) ap;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      ap = new("ap", this);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(virtual apb_if)::get(this, "", "vif", vif)) begin
        `uvm_fatal("NOVIF", "no virtual interface")
      end
    endfunction

    task run_phase(uvm_phase phase);
      forever begin
        @(posedge vif.clk_i);
        if (vif.rst_n && vif.req.psel && vif.req.penable && vif.rsp.pready) begin
          apb_item item = apb_item::type_id::create("item");
          item.write = vif.req.pwrite;
          item.addr  = vif.req.paddr[11:0];
          item.data  = item.write ? vif.req.pwdata : vif.rsp.prdata;
          ap.write(item);
        end
      end
    endtask
  endclass

  class apb_agent extends uvm_agent;
    `uvm_component_utils(apb_agent)
    apb_driver                driver;
    apb_monitor               monitor;
    uvm_sequencer #(apb_item) sequencer;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      driver    = apb_driver::type_id::create("driver", this);
      monitor   = apb_monitor::type_id::create("monitor", this);
      sequencer = uvm_sequencer#(apb_item)::type_id::create("sequencer", this);
    endfunction

    function void connect_phase(uvm_phase phase);
      driver.seq_item_port.connect(sequencer.seq_item_export);
    endfunction
  endclass

  // Predicts the scratch register, and that bytes come back in order in loopback mode.
  class uart_scoreboard extends uvm_subscriber #(apb_item);
    `uvm_component_utils(uart_scoreboard)
    bit [7:0]    sent[$];
    bit [7:0]    scratch;
    bit [7:0]    mask = 8'hFF;
    bit          dlab;
    int unsigned byte_count;
    int unsigned scratch_count;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void write(apb_item t);
      bit [7:0] value = t.data[7:0];
      case (t.addr)
        AddrLcr: begin
          if (t.write) begin
            dlab = value[7];
            mask = 8'hFF >> (3 - int'(value[1:0]));
          end
        end
        AddrData: begin
          if (!dlab && t.write) begin
            sent.push_back(value & mask);
          end else if (!dlab) begin
            if (sent.size() == 0) begin
              `uvm_error("UART", $sformatf("read %02x, but nothing was sent", value))
            end else begin
              bit [7:0] want = sent.pop_front();
              if (value != want) begin
                `uvm_error("UART", $sformatf("read %02x, want %02x", value, want))
              end
              byte_count++;
            end
          end
        end
        AddrLsr: begin
          if (!t.write && (value & 8'h1E) != 0) begin
            `uvm_error("UART", $sformatf("unexpected line status %02x", value))
          end
        end
        AddrScr: begin
          if (t.write) begin
            scratch = value;
          end else begin
            if (value != scratch) begin
              `uvm_error("UART", $sformatf("scratch %02x, want %02x", value, scratch))
            end
            scratch_count++;
          end
        end
        default: ;
      endcase
    endfunction

    function void check_phase(uvm_phase phase);
      if (sent.size() != 0) `uvm_error("UART", $sformatf("%0d bytes lost", sent.size()))
      if (byte_count == 0 || scratch_count == 0) `uvm_error("UART", "no traffic was checked")
      `uvm_info("UART", $sformatf("checked %0d bytes and %0d scratch reads", byte_count,
                                  scratch_count), UVM_LOW)
    endfunction
  endclass

  class uart_loopback_seq extends uvm_sequence #(apb_item);
    `uvm_object_utils(uart_loopback_seq)

    function new(string name = "uart_loopback_seq");
      super.new(name);
    endfunction

    task access(bit write, bit [11:0] addr, inout bit [31:0] data);
      apb_item item = apb_item::type_id::create("item");
      start_item(item);
      item.write = write;
      item.addr  = addr;
      item.data  = data;
      finish_item(item);
      data = item.data;
    endtask

    task wr(bit [11:0] addr, bit [31:0] data);
      bit [31:0] value = data;
      access(1'b1, addr, value);
    endtask

    task rd(bit [11:0] addr, output bit [31:0] data);
      data = '0;
      access(1'b0, addr, data);
    endtask

    task body();
      bit [31:0] value;
      repeat (20) begin
        bit [7:0]    lcr    = 8'($urandom_range(63));
        int unsigned to_send = $urandom_range(1, 16);
        wr(AddrDlf, $urandom_range(63));
        wr(AddrLcr, 32'(8'h80 | lcr));
        wr(AddrData, $urandom_range(1, 3));
        wr(AddrIer, 0);
        wr(AddrLcr, 32'(lcr));
        wr(AddrFcr, 32'h07);
        wr(AddrMcr, 32'h10);  // loopback
        repeat (to_send) begin
          wr(AddrData, $urandom());
          if ($urandom_range(3) == 0) begin
            wr(AddrScr, $urandom());
            rd(AddrScr, value);
          end
        end
        do rd(AddrLsr, value); while (!value[6]);  // all sent
        repeat (200) rd(AddrIer, value);           // the last stop bit reaches the receiver
        rd(AddrLsr, value);
        while (value[0]) begin
          rd(AddrData, value);
          rd(AddrLsr, value);
        end
      end
    endtask
  endclass

  class uart_env extends uvm_env;
    `uvm_component_utils(uart_env)
    apb_agent       agent;
    uart_scoreboard scoreboard;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      agent      = apb_agent::type_id::create("agent", this);
      scoreboard = uart_scoreboard::type_id::create("scoreboard", this);
    endfunction

    function void connect_phase(uvm_phase phase);
      agent.monitor.ap.connect(scoreboard.analysis_export);
    endfunction
  endclass

  class uart_loopback_test extends uvm_test;
    `uvm_component_utils(uart_loopback_test)
    uart_env env;

    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      env = uart_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
      uart_loopback_seq seq = uart_loopback_seq::type_id::create("seq");
      phase.raise_objection(this);
      seq.start(env.agent.sequencer);
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server server = uvm_report_server::get_server();
      if (server.get_severity_count(UVM_ERROR) + server.get_severity_count(UVM_FATAL) == 0) begin
        $display("UVM TEST PASSED");
      end else begin
        $display("UVM TEST FAILED");
      end
    endfunction
  endclass

endpackage
