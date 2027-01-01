// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// CPU subsystem: Hazard3 (RV32IMC), memories and peripherals.
//
//   0x0000_0000 block RAM        0x4000_4000 watchdog
//   0x1000_0000 boot ROM         0x4000_5000 Ethernet registers
//   0x4000_0000 UART             0x4000_6000 Ethernet receive buffers
//   0x4000_1000 timer            0x4000_7000 Ethernet transmit buffer
//   0x4000_2000 GPIO             0x8000_0000 SDRAM
//   0x4000_3000 SPI flash        0x4000_8000 copy engine
//                                0x4000_9000 display
//                                0x4000_A000 emulated machine, if there is one
//                                0x4000_B000 sound
//                                0x4000_C000 USB
//
// The CPU starts in the boot ROM, which holds the network flash loader. Instructions and data have
// separate AHB-Lite ports, each with a cache for the SDRAM. Interrupts use the standard RISC-V causes: 7
// for the timer and 11 for the UART, Ethernet, copy engine, display, sound and USB, which share a line.
//
// The watchdog resets everything in here except its own record of having done so.

module pano_soc #(
  parameter int unsigned RamBytes    = 16 * 1024,
  parameter int unsigned ICacheBytes = 8 * 1024,
  parameter int unsigned DCacheBytes = 8 * 1024,
  parameter              RomInitFile = "",
  parameter logic [31:0] BootAddr    = pano_soc_pkg::RomBase,
  parameter int unsigned NumGpo      = 3,
  parameter int unsigned NumGpi      = 1,
  parameter pano_soc_pkg::machine_e Machine = pano_soc_pkg::MachineNone
) (
  input  logic              clk_i,
  input  logic              rst_ni,

  // Inputs must already be synchronous to clk_i.
  input  logic              uart_rx_i,
  output logic              uart_tx_o,
  output logic [NumGpo-1:0] gpio_o,
  input  logic [NumGpi-1:0] gpio_i,

  // SPI flash
  output logic              spi_cs_no,
  output logic              spi_sck_o,
  output logic              spi_mosi_o,
  input  logic              spi_miso_i,

  // Ethernet PHY. The status inputs must be synchronous to clk_i.
  input  logic                  eth_ready_i,
  input  logic                  eth_led_ni,
  input  logic                  eth_int_i,
  output logic                  eth_mdc_o,
  output pano_g1_pkg::pad_out_t eth_mdio_o,
  input  logic                  eth_mdio_i,
  input  logic                  clk_eth_rx_i,
  input  pano_g1_pkg::mii_rx_t  eth_rx_i,
  input  logic                  clk_eth_tx_i,
  output pano_g1_pkg::mii_tx_t  eth_tx_o,

  // Display. The colour follows the request by one clock, and is valid while vga_active_o is 1.
  input  pano_g1_pkg::vga_req_t vga_req_i,
  output pano_g1_pkg::rgb_t     vga_rgb_o,
  output logic                  vga_active_o,

  // Sound codec
  output pano_g1_pkg::audio_t   audio_o,
  output pano_g1_pkg::pad_out_t audio_scl_o,
  input  logic                  audio_scl_i,
  output pano_g1_pkg::pad_out_t audio_sda_o,
  input  logic                  audio_sda_i,

  // USB host controller, through usb_host_if, and its hub's control lines
  input  logic                  usb_ready_i,
  output pano_g1_pkg::usb_req_t usb_req_o,
  input  pano_g1_pkg::usb_rsp_t usb_rsp_i,
  input  logic                  usb_irq_ni,
  output pano_g1_pkg::pad_out_t hub_scl_o,
  input  logic                  hub_scl_i,
  output pano_g1_pkg::pad_out_t hub_sda_o,
  input  logic                  hub_sda_i,

  // SDRAM
  output pano_g1_pkg::sdram_req_t sdram_o,
  input  logic [63:0]             sdram_rdata_i
);

  localparam int unsigned RamWords     = RamBytes / 4;
  localparam int unsigned RamAddrWidth = $clog2(RamWords);
  localparam int unsigned RomWords     = 2048;
  localparam int unsigned RomAddrWidth = $clog2(RomWords);

  ///////////
  // Reset //
  ///////////

  logic wdt_rst, rst_soc_n;

  prim_rst_sync u_rst_sync (
    .clk_i,
    .rst_ni(rst_ni & ~wdt_rst),
    .rst_no(rst_soc_n)
  );

  /////////
  // CPU //
  /////////

  pano_soc_pkg::ahb_req_t ibus_req, dbus_req;
  pano_soc_pkg::ahb_rsp_t ibus_rsp, dbus_rsp;
  logic                   irq_uart, irq_timer, irq_eth, irq_dma, irq_disp, irq_audio, irq_usb;
  logic                   pwrup_req;
  logic                   fence_i, fence_d, fence_rdy;

  hazard3_cpu_2port #(
    .RESET_VECTOR      (BootAddr),
    .MTVEC_INIT        (BootAddr),
    .EXTENSION_A       (0),
    .EXTENSION_C       (1),
    .EXTENSION_M       (1),
    .EXTENSION_ZIFENCEI(1),
    .CSR_M_MANDATORY   (1),
    .CSR_M_TRAP        (1),
    .CSR_COUNTER       (1),
    .NUM_IRQS          (1),
    .MUL_FAST          (1),
    .MUL_FASTER        (1),
    .MULH_FAST         (1),
    .FAST_BRANCHCMP    (1),
    .BRANCH_PREDICTOR  (1)
  ) u_cpu (
    .clk                       (clk_i),
    .clk_always_on             (clk_i),
    .rst_n                     (rst_soc_n),
    .pwrup_req                 (pwrup_req),
    .pwrup_ack                 (pwrup_req),
    .clk_en                    (),
    .unblock_out               (),
    .unblock_in                (1'b0),
    .i_haddr                   (ibus_req.addr),
    .i_hwrite                  (ibus_req.write),
    .i_htrans                  (ibus_req.trans),
    .i_hsize                   (ibus_req.size),
    .i_hburst                  (),
    .i_hprot                   (),
    .i_hmastlock               (),
    .i_hmaster                 (),
    .i_hready                  (ibus_rsp.ready),
    .i_hresp                   (ibus_rsp.resp),
    .i_hwdata                  (ibus_req.wdata),
    .i_hrdata                  (ibus_rsp.rdata),
    .d_haddr                   (dbus_req.addr),
    .d_hwrite                  (dbus_req.write),
    .d_htrans                  (dbus_req.trans),
    .d_hsize                   (dbus_req.size),
    .d_hburst                  (),
    .d_hprot                   (),
    .d_hmastlock               (),
    .d_hmaster                 (),
    .d_hexcl                   (),
    .d_hready                  (dbus_rsp.ready),
    .d_hresp                   (dbus_rsp.resp),
    .d_hexokay                 (1'b0),
    .d_hwdata                  (dbus_req.wdata),
    .d_hrdata                  (dbus_rsp.rdata),
    .fence_i_vld               (fence_i),
    .fence_d_vld               (fence_d),
    .fence_rdy                 (fence_rdy),
    .dbg_req_halt              (1'b0),
    .dbg_req_halt_on_reset     (1'b0),
    .dbg_req_resume            (1'b0),
    .dbg_halted                (),
    .dbg_running               (),
    .dbg_data0_rdata           ('0),
    .dbg_data0_wdata           (),
    .dbg_data0_wen             (),
    .dbg_instr_data            ('0),
    .dbg_instr_data_vld        (1'b0),
    .dbg_instr_data_rdy        (),
    .dbg_instr_caught_exception(),
    .dbg_instr_caught_ebreak   (),
    .dbg_sbus_addr             ('0),
    .dbg_sbus_write            (1'b0),
    .dbg_sbus_size             ('0),
    .dbg_sbus_vld              (1'b0),
    .dbg_sbus_rdy              (),
    .dbg_sbus_err              (),
    .dbg_sbus_wdata            ('0),
    .dbg_sbus_rdata            (),
    .mhartid_val               ('0),
    .eco_version               ('0),
    .irq                       (irq_uart | irq_eth | irq_dma | irq_disp | irq_audio |
                      irq_usb),
    .soft_irq                  (1'b0),
    .timer_irq                 (irq_timer)
  );

  ///////////
  // Buses //
  ///////////

  logic                         ibus_hready, dbus_hready;
  pano_soc_pkg::ahb_req_t       iram_req, dram_req, irom_req, drom_req, bridge_req;
  pano_soc_pkg::ahb_req_t       isdram_req, dsdram_req;
  pano_soc_pkg::ahb_rsp_t       iram_rsp, dram_rsp, irom_rsp, drom_rsp, bridge_rsp;
  pano_soc_pkg::ahb_rsp_t       isdram_rsp, dsdram_rsp;

  ahb_demux #(
    .NumDev(3),
    .Base  ({pano_soc_pkg::SdramBase, pano_soc_pkg::RomBase, pano_soc_pkg::RamBase}),
    .Mask  ({pano_soc_pkg::SdramMask, pano_soc_pkg::RomMask, pano_soc_pkg::RamMask})
  ) u_ibus_demux (
    .clk_i,
    .rst_ni(rst_soc_n),
    .req_i    (ibus_req),
    .rsp_o    (ibus_rsp),
    .hready_o (ibus_hready),
    .dev_req_o({isdram_req, irom_req, iram_req}),
    .dev_rsp_i({isdram_rsp, irom_rsp, iram_rsp})
  );

  ahb_demux #(
    .NumDev(4),
    .Base  ({pano_soc_pkg::SdramBase, pano_soc_pkg::ApbBase,
             pano_soc_pkg::RomBase, pano_soc_pkg::RamBase}),
    .Mask  ({pano_soc_pkg::SdramMask, pano_soc_pkg::ApbMask,
             pano_soc_pkg::RomMask, pano_soc_pkg::RamMask})
  ) u_dbus_demux (
    .clk_i,
    .rst_ni(rst_soc_n),
    .req_i    (dbus_req),
    .rsp_o    (dbus_rsp),
    .hready_o (dbus_hready),
    .dev_req_o({dsdram_req, bridge_req, drom_req, dram_req}),
    .dev_rsp_i({dsdram_rsp, bridge_rsp, drom_rsp, dram_rsp})
  );

  /////////
  // RAM //
  /////////

  logic                    iram_en, dram_en;
  logic [3:0]              iram_we, dram_we;
  logic [RamAddrWidth-1:0] iram_addr, dram_addr;
  logic [31:0]             iram_wdata, iram_rdata, dram_wdata, dram_rdata;

  ahb_ram #(
    .Depth(RamWords)
  ) u_ahb_iram (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i   (ibus_hready),
    .req_i      (iram_req),
    .rsp_o      (iram_rsp),
    .ram_req_o  (iram_en),
    .ram_we_o   (iram_we),
    .ram_addr_o (iram_addr),
    .ram_wdata_o(iram_wdata),
    .ram_rdata_i(iram_rdata)
  );

  ahb_ram #(
    .Depth(RamWords)
  ) u_ahb_dram (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i   (dbus_hready),
    .req_i      (dram_req),
    .rsp_o      (dram_rsp),
    .ram_req_o  (dram_en),
    .ram_we_o   (dram_we),
    .ram_addr_o (dram_addr),
    .ram_wdata_o(dram_wdata),
    .ram_rdata_i(dram_rdata)
  );

  prim_ram_1r1rw #(
    .Depth(RamWords)
  ) u_ram (
    .clk_i,
    .a_req_i  (iram_en),
    .a_addr_i (iram_addr),
    .a_rdata_o(iram_rdata),
    .b_req_i  (dram_en),
    .b_we_i   (dram_we),
    .b_addr_i (dram_addr),
    .b_wdata_i(dram_wdata),
    .b_rdata_o(dram_rdata)
  );

  // The instruction port never writes.
  logic unused_iram;
  assign unused_iram = ^{iram_we, iram_wdata};

  //////////////
  // Boot ROM //
  //////////////

  logic                    irom_en, drom_en;
  logic [RomAddrWidth-1:0] irom_addr, drom_addr;
  logic [31:0]             irom_rdata, drom_rdata;

  ahb_rom #(
    .Depth(RomWords)
  ) u_ahb_irom (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i   (ibus_hready),
    .req_i      (irom_req),
    .rsp_o      (irom_rsp),
    .rom_req_o  (irom_en),
    .rom_addr_o (irom_addr),
    .rom_rdata_i(irom_rdata)
  );

  ahb_rom #(
    .Depth(RomWords)
  ) u_ahb_drom (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i   (dbus_hready),
    .req_i      (drom_req),
    .rsp_o      (drom_rsp),
    .rom_req_o  (drom_en),
    .rom_addr_o (drom_addr),
    .rom_rdata_i(drom_rdata)
  );

  prim_rom_2r #(
    .Depth      (RomWords),
    .MemInitFile(RomInitFile)
  ) u_rom (
    .clk_i,
    .a_req_i  (irom_en),
    .a_addr_i (irom_addr),
    .a_rdata_o(irom_rdata),
    .b_req_i  (drom_en),
    .b_addr_i (drom_addr),
    .b_rdata_o(drom_rdata)
  );

  ///////////
  // SDRAM //
  ///////////

  typedef enum int unsigned {
    MemData  = 0,
    MemInstr = 1,
    MemDma   = 2,
    MemDisp  = 3,
    MemMachine = 4,
    MemPicture = 5
  } mem_port_e;
  localparam int unsigned NumMemPorts = (Machine == pano_soc_pkg::MachineNone) ? 4 : 6;

  pano_soc_pkg::mem_req_t [NumMemPorts-1:0] mem_req;
  pano_soc_pkg::mem_rsp_t [NumMemPorts-1:0] mem_rsp;
  logic                                     dcache_idle, icache_flushed;
  logic                                     snoop_valid, snoop_ready;
  logic [24:5]                              snoop_addr;

  ahb_cache #(
    .SizeBytes(ICacheBytes)
  ) u_icache (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i (ibus_hready),
    .req_i    (isdram_req),
    .rsp_o    (isdram_rsp),
    .flush_i  (fence_i & dcache_idle),
    .flushed_o(icache_flushed),
    .idle_o   (),
    .snoop_valid_i(1'b0),
    .snoop_addr_i ('0),
    .snoop_ready_o(),
    .mem_req_o(mem_req[MemInstr]),
    .mem_rsp_i(mem_rsp[MemInstr])
  );

  ahb_cache #(
    .SizeBytes(DCacheBytes),
    .Writable (1'b1),
    .Snooping (1'b1)
  ) u_dcache (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i (dbus_hready),
    .req_i    (dsdram_req),
    .rsp_o    (dsdram_rsp),
    .flush_i  (1'b0),
    .flushed_o(),
    .idle_o   (dcache_idle),
    .snoop_valid_i(snoop_valid),
    .snoop_addr_i (snoop_addr),
    .snoop_ready_o(snoop_ready),
    .mem_req_o(mem_req[MemData]),
    .mem_rsp_i(mem_rsp[MemData])
  );

  // A fence waits until earlier writes are in the SDRAM. fence.i then also empties the instruction cache.
  assign fence_rdy = dcache_idle & (~fence_i | icache_flushed);

  sdram_ctrl #(
    .NumPorts(NumMemPorts)
  ) u_sdram_ctrl (
    .clk_i,
    .rst_ni(rst_soc_n),
    .req_i(mem_req),
    .rsp_o(mem_rsp),
    .sdram_o,
    .sdram_rdata_i
  );

  logic unused_fence;
  assign unused_fence = fence_d;

  /////////////////
  // Peripherals //
  /////////////////

  pano_soc_pkg::apb_req_t                              apb_req;
  pano_soc_pkg::apb_rsp_t                              apb_rsp;
  pano_soc_pkg::apb_req_t [pano_soc_pkg::NumApbDev-1:0] apb_dev_req;
  pano_soc_pkg::apb_rsp_t [pano_soc_pkg::NumApbDev-1:0] apb_dev_rsp;

  ahb_to_apb u_ahb_to_apb (
    .clk_i,
    .rst_ni(rst_soc_n),
    .hready_i(dbus_hready),
    .req_i   (bridge_req),
    .rsp_o   (bridge_rsp),
    .apb_o   (apb_req),
    .apb_i   (apb_rsp)
  );

  apb_demux #(
    .NumDev(pano_soc_pkg::NumApbDev)
  ) u_apb_demux (
    .req_i    (apb_req),
    .rsp_o    (apb_rsp),
    .dev_req_o(apb_dev_req),
    .dev_rsp_i(apb_dev_rsp)
  );

  apb_uart u_uart (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i(apb_dev_req[pano_soc_pkg::ApbUart]),
    .apb_o(apb_dev_rsp[pano_soc_pkg::ApbUart]),
    .irq_o(irq_uart),
    .rx_i (uart_rx_i),
    .tx_o (uart_tx_o)
  );

  apb_timer u_timer (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i(apb_dev_req[pano_soc_pkg::ApbTimer]),
    .apb_o(apb_dev_rsp[pano_soc_pkg::ApbTimer]),
    .irq_o(irq_timer)
  );

  apb_gpio #(
    .NumOut(NumGpo),
    .NumIn (NumGpi)
  ) u_gpio (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i (apb_dev_req[pano_soc_pkg::ApbGpio]),
    .apb_o (apb_dev_rsp[pano_soc_pkg::ApbGpio]),
    .gpio_o,
    .gpio_i
  );

  apb_spi u_spi (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i(apb_dev_req[pano_soc_pkg::ApbSpi]),
    .apb_o(apb_dev_rsp[pano_soc_pkg::ApbSpi]),
    .spi_cs_no,
    .spi_sck_o,
    .spi_mosi_o,
    .spi_miso_i
  );

  apb_wdt u_wdt (
    .clk_i,
    .rst_por_ni(rst_ni),
    .rst_ni(rst_soc_n),
    .apb_i     (apb_dev_req[pano_soc_pkg::ApbWdt]),
    .apb_o     (apb_dev_rsp[pano_soc_pkg::ApbWdt]),
    .wdt_rst_o (wdt_rst)
  );

  logic        dma_re, dma_rbusy, dma_we, dma_wbusy;
  logic [11:2] dma_raddr;
  logic [10:2] dma_waddr;
  logic [31:0] dma_rdata, dma_wdata;

  apb_dma u_dma (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i        (apb_dev_req[pano_soc_pkg::ApbDma]),
    .apb_o        (apb_dev_rsp[pano_soc_pkg::ApbDma]),
    .irq_o        (irq_dma),
    .cpu_idle_i   (dcache_idle),
    .snoop_valid_o(snoop_valid),
    .snoop_addr_o (snoop_addr),
    .snoop_ready_i(snoop_ready),
    .eth_re_o     (dma_re),
    .eth_raddr_o  (dma_raddr),
    .eth_rdata_i  (dma_rdata),
    .eth_rbusy_i  (dma_rbusy),
    .eth_we_o     (dma_we),
    .eth_waddr_o  (dma_waddr),
    .eth_wdata_o  (dma_wdata),
    .eth_wbusy_i  (dma_wbusy),
    .mem_req_o    (mem_req[MemDma]),
    .mem_rsp_i    (mem_rsp[MemDma])
  );

  logic [24:7] machine_picture;
  logic        frame_end;
  logic        sound_valid;
  logic [31:0] sound_data;           // right and left

  if (Machine != pano_soc_pkg::MachineNone) begin : gen_machine
    apb_machine #(
      .Machine(Machine)
    ) u_machine (
      .clk_i,
      .rst_ni       (rst_soc_n),
      .apb_i        (apb_dev_req[pano_soc_pkg::ApbMachine]),
      .apb_o        (apb_dev_rsp[pano_soc_pkg::ApbMachine]),
      .shown_i      (frame_end),
      .picture_o    (machine_picture),
      .sound_valid_o(sound_valid),
      .sound_data_o (sound_data),
      .cache_req_o  (mem_req[MemMachine]),
      .cache_rsp_i  (mem_rsp[MemMachine]),
      .picture_req_o(mem_req[MemPicture]),
      .picture_rsp_i(mem_rsp[MemPicture])
    );
  end else begin : gen_no_machine
    assign apb_dev_rsp[pano_soc_pkg::ApbMachine] = '{pready: 1'b1, default: '0};
    assign machine_picture = '0;
    assign sound_valid     = 1'b0;
    assign sound_data      = '0;

    logic unused_machine;
    assign unused_machine = ^{apb_dev_req[pano_soc_pkg::ApbMachine], frame_end};
  end

  apb_audio u_audio (
    .clk_i,
    .rst_ni         (rst_soc_n),
    .apb_i          (apb_dev_req[pano_soc_pkg::ApbAudio]),
    .apb_o          (apb_dev_rsp[pano_soc_pkg::ApbAudio]),
    .irq_o          (irq_audio),
    .machine_valid_i(sound_valid),
    .machine_data_i (sound_data),
    .audio_o,
    .scl_o          (audio_scl_o),
    .scl_i          (audio_scl_i),
    .sda_o          (audio_sda_o),
    .sda_i          (audio_sda_i)
  );

  apb_usb u_usb (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i (apb_dev_req[pano_soc_pkg::ApbUsb]),
    .apb_o (apb_dev_rsp[pano_soc_pkg::ApbUsb]),
    .irq_o (irq_usb),
    .usb_ready_i,
    .usb_req_o,
    .usb_rsp_i,
    .usb_irq_ni,
    .scl_o (hub_scl_o),
    .scl_i (hub_scl_i),
    .sda_o (hub_sda_o),
    .sda_i (hub_sda_i)
  );

  apb_disp u_disp (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i    (apb_dev_req[pano_soc_pkg::ApbDisp]),
    .apb_o    (apb_dev_rsp[pano_soc_pkg::ApbDisp]),
    .irq_o    (irq_disp),
    .vga_req_i,
    .vga_rgb_o,
    .active_o (vga_active_o),
    .picture_i  (machine_picture),
    .frame_end_o(frame_end),
    .mem_req_o(mem_req[MemDisp]),
    .mem_rsp_i(mem_rsp[MemDisp])
  );

  apb_eth u_eth (
    .clk_i,
    .rst_ni(rst_soc_n),
    .apb_i      (apb_dev_req[pano_soc_pkg::ApbEth]),
    .apb_o      (apb_dev_rsp[pano_soc_pkg::ApbEth]),
    .rxbuf_i    (apb_dev_req[pano_soc_pkg::ApbEthRxBuf]),
    .rxbuf_o    (apb_dev_rsp[pano_soc_pkg::ApbEthRxBuf]),
    .txbuf_i    (apb_dev_req[pano_soc_pkg::ApbEthTxBuf]),
    .txbuf_o    (apb_dev_rsp[pano_soc_pkg::ApbEthTxBuf]),
    .irq_o      (irq_eth),
    .dma_re_i   (dma_re),
    .dma_raddr_i(dma_raddr),
    .dma_rdata_o(dma_rdata),
    .dma_rbusy_o(dma_rbusy),
    .dma_we_i   (dma_we),
    .dma_waddr_i(dma_waddr),
    .dma_wdata_i(dma_wdata),
    .dma_wbusy_o(dma_wbusy),
    .phy_ready_i(eth_ready_i),
    .phy_led_ni (eth_led_ni),
    .phy_int_i  (eth_int_i),
    .mdc_o      (eth_mdc_o),
    .mdio_o     (eth_mdio_o),
    .mdio_i     (eth_mdio_i),
    .clk_rx_i   (clk_eth_rx_i),
    .mii_rx_i   (eth_rx_i),
    .clk_tx_i   (clk_eth_tx_i),
    .mii_tx_o   (eth_tx_o)
  );

endmodule
