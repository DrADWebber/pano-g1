# Verification plan

How we check the design described in the [specification](../spec/README.md). Current results are in
[STATUS.md](STATUS.md), which `make regress` writes.

## Approach

Simulation runs on Verilator, with several independent methods so that they do not share blind spots.

| Method | Used for | Where |
|---|---|---|
| Lint | All our RTL in 15 configurations, with Verilator and slang. Both the simulation and the Xilinx cells | `scripts/verification/run_lint.py` |
| Style | Verible, lowRISC rules | `verification/lint` |
| Formal proofs | Blocks where every order of events matters. They hold for all inputs, and most of them for any length of time | `verification/formal` |
| Clock crossings | Every path between two clocks in the whole design, for each machine | `scripts/verification/check_cdc.py` |
| riscv-formal | The CPU against the instruction set, with our settings. By hand, because it takes hours | `scripts/verification/run_riscv_formal.py` |
| Routed design | The netlist from ISE starts the loader, and the bitstream is compared with the flash file of ISE's own tool | `verification/netlist` |
| Synthesis | Yosys: no latches, and it fits | `make synth` |
| Software checks | Cppcheck and GCC's analyzer on the loader, ruff and ShellCheck on scripts | `ruff.toml`, `Makefile` |
| Assertions (SVA) | Bus protocol and FIFO rules, checked during every CPU and UART simulation | `verification/sva` |
| Register check | Hardware, RTL constants and software against one register map | `docs/spec/pano_soc.rdl` |
| SystemVerilog testbenches | Board-level pin timing | `verification/tb` |
| cocotb | Directed and random tests of one block | `verification/cocotb/<block>` |
| pyuvm | Random UART and Ethernet traffic with agents, a scoreboard and functional coverage | `verification/pyuvm` |
| Loader tests | The loader on a simulated G1, network and flash, driven by the real `g1flash` | `verification/loader` |
| SystemVerilog UVM | UART loopback, on the uvm-verilator library | `verification/uvm/uart` |
| Official riscv-tests | CPU instructions, including on our buses and RAM | `verification/isa` |
| SingleStepTests | The 6502, 65SC02 and Z80 of the emulated machines: every bus cycle of 1,000 cases for each opcode, or 100 for the Z80. Then recorded programs with interrupts, from the CPU models of `fruitjam-emu` | `verification/machine` |
| C++ simulation | Running firmware quickly | `verification/sim` |
| Terminal tests | The terminal's text and escape sequences, without the hardware | `verification/terminal` |
| Zephyr | Sample programs and Zephyr's own kernel tests | `sw/zephyr` |
| Fault injection | Checking that the tests notice bugs | `scripts/verification/inject_faults.py` |

**Unknown values:** Verilator has no X values. Registers and unknown assignments start with random
values instead, and the seed is printed so that a failure can be repeated. The SystemVerilog
testbenches are the exception.

**Time in the loader tests:** `loader_sim.hex` is the real loader with its time constants divided by 100, and
the flash model's erase and program times are scaled to match. Most tests also use small erase sectors.
`loader-flash-full` uses the real sizes, and also writes the bitstream from `make ise`. That takes about 45 minutes.

**Code coverage:** the goal is 100% of the lines, branches, expressions, toggles and cover properties of `rtl/soc`,
`rtl/prim` and the checkers in `verification/sva`, in the tests of the blocks alone. `make coverage` fails below that, and
runs in the regression. `verification/coverage_waivers.toml` lists what cannot be covered, each with its reason. Only what
cannot happen may be on the list. If something on it gets covered after all, or an entry no longer matches anything,
`make coverage` fails as well. Two settings keep the figures honest: registers start with zeros in these runs, since a
random value that a reset changes would count as a toggle, and wide signals are included. Coverage shows what the tests
have reached, and not that they would notice a fault there. Fault injection is for that.

A few tests put a long counter just before its end, because counting there takes too long: `cocotb-wdt: every_width`,
`cocotb-wdt: shorter_while_running`, `cocotb-eth: counters_wrap` and `cocotb-disp: interrupt`.

**Formal proofs:** each file in `verification/formal` states what one block must do, in plain assertions, because
Yosys does not read the `|=>` style used in `verification/sva`. Each proof also has cover points, which show that
the interesting cases can happen and that its assumptions do not rule everything out.

| Block | What is proven |
|---|---|
| FIFO, 4 and 16 deep | Every accepted word comes out once, in order; the flags are right |
| Clock-crossing pulse | Each pulse arrives exactly once, for any two clocks, if pulses are 3 destination clocks apart |
| Timer | Byte writes, counting and the interrupt, for all 64 bits |
| Watchdog | Resets exactly 2^(WIDTH + 1) clocks after it was fed, for every WIDTH |
| AHB to APB bridge | One correct APB access for each transfer, whatever stalls |
| AHB demultiplexer | Only the owner of an address sees the transfer; others get an error |
| RAM port | A read returns what was last written, for its largest supported size, bytes and stalls |
| Ethernet receiver | Never writes to a buffer that the CPU owns, whatever the PHY sends |
| Ethernet transmitter | Preamble, length, padding and gap, for every length |
| Ethernet, between its clocks | Frames, lengths and buffers cross correctly for any three clocks, with synchronizers that settle at random |
| Caches | A read returns the last value written, with stores, `fence.i` and copies at any moment |
| SDRAM controller | The order and distance of commands, each request served once, and data at the right port. Refreshes in time, for 120 clocks |
| Copy engine | The right bytes, no others, and the check sum. For 45 to 108 clocks: any copy of one or two rows up to 31 bytes wide while nothing waits, and one awkward copy with any timing. Most of these take over ten minutes, so they only run on request |
| UART | A frame of any format is received as it was sent |
| SPI controller | All modes, for 40 clocks |
| ROM port, USB bridge | Errors outside the ROM; the setup and hold times of the USB chip |

**Clock crossings:** three checks cover them. `make cdc` finds every path from one clock to another, and accepts only a
synchronizer or an entry on a list with a reason. The proof `eth_cdc` covers the protocols behind those reasons. In
ISE, `constraints/pano_g1.ucf` limits the delay of each such path to 40 ns, so that data is there before the
synchronized signal which announces it.

**riscv-formal:** 80 checks of every short program, with any timing of the bus. All pass with
`--depth 12`. Three of them, `bus_imem`, `bus_imem_fault` and `bus_dmem`, only look at the first 9 clocks, because with 15 they
gave no answer in three hours. They do notice a wrong instruction or wrong data. It is told that memory does not change
between two fetches and that no program jumps into the middle of an instruction, because of the
[limit of the CPU](../spec/README.md#cpu-limits). `--overlap` leaves the second one out, and then checks fail.

## Rules

1. Tests come from the specification, not from the RTL. A disagreement stays a failing test until one of them is fixed.
2. Every requirement has a test, or is marked as a gap below. `make docs-check` checks this.
3. Suites with random stimulus run with 10 seeds in a regression. A failure prints its seed.
4. A new block needs directed tests, a check against the register map, and at least one injected fault that
   those tests catch.
5. An exit code is not enough: a suite also reports how many tests ran, and functional coverage must be complete.
6. Code coverage of the blocks stays at 100%. What cannot happen gets a waiver with the reason; what can gets a test.

## Requirements

Each entry names a make target, and the test where only one matters.

| Requirement | Tests | Notes |
|---|---|---|
| SYS-1 | `ise`, `synth` | ISE checks the fit, the pins and the timing, for the slower speed grade |
| SYS-2 | `cocotb-fabric`, `formal: fv_ahb_to_apb`, `formal: fv_ahb_ram` | Protocol assertions also run in every CPU simulation |
| SYS-3 | `isa-ram`, `isa-sdram` | From both memories |
| SYS-4 | `cocotb-fabric: errors`, `formal: fv_ahb_demux` | Includes the ends of the RAM and ROM, and writes to the ROM |
| SYS-5 | `zephyr-hello`, `zephyr-panel`, `cocotb-soc`, `loader-boot: test_zephyr_drivers` | Zephyr's kernel tests also run |
| SYS-6 | `docs-check`, `cocotb-uart: register_map`, `cocotb-timer: register_map`, `cocotb-gpio: register_map`, `cocotb-spi: register_map`, `cocotb-wdt: register_map`, `cocotb-eth: register_map` | Reset values, access types and undefined bits |
| SYS-7 | `loader-zephyr-net` | Ping, UDP, TCP, bursts and the cable, on the whole chip |
| UART-1 | `pyuvm-uart`, `uvm-uart`, `cocotb-uart: registers` | Every format, both directions at once |
| UART-2 | `cocotb-uart: baud_rate_accuracy` | |
| UART-3 | `cocotb-uart: receive_tolerates_baud_mismatch`, `cocotb-uart: start_bit_glitch` | |
| UART-4 | `pyuvm-uart: UartErrorTest`, `cocotb-uart: receive_errors`, `cocotb-uart: overrun` | |
| UART-5 | `cocotb-uart: receive_interrupts`, `cocotb-uart: transmit_interrupt`, `pyuvm-uart` | |
| TMR-1 | `cocotb-timer`, `formal: fv_timer` | |
| GPIO-1 | `cocotb-gpio`, `cocotb-soc` | |
| SPI-1 | `cocotb-spi: modes`, `cocotb-spi: clock_rates` | |
| SPI-2 | `cocotb-spi: fifos` | |
| WDT-1 | `cocotb-wdt: expiry`, `cocotb-wdt: every_width`, `cocotb-wdt: feeding`, `formal: fv_wdt` | |
| WDT-2 | `cocotb-wdt: expiry`, `loader-boot: test_crash_returns_to_loader` | |
| VGA-1 | `tb_pano_g1_top` | |
| VGA-2 | `cocotb-disp: pictures`, `cocotb-disp: slow_memory`, `zephyr-screen` | Every pixel at the DAC, while another port never pauses |
| VGA-3 | `cocotb-disp: pictures`, `cocotb-disp: interrupt` | |
| VGA-4 | `terminal`, `zephyr-terminal` | Every sequence on the computer that runs the tests, also with random input. Then the text is read back from the picture |
| VGA-5 | `loader-zephyr-net: test_monitor` | Text scrolls while frames come and go. Both use the copy engine |
| VGA-6 | `cocotb-disp: modes` | Whole frames in every mode, while another port never pauses |
| SND-1 | `cocotb-audio: plays_samples`, `cocotb-audio: full_buffer`, `zephyr-sound` | Every sample at the codec's pins |
| SND-2 | `cocotb-audio: machine_with_stops`, `zephyr-lynx`, `zephyr-c64`, `zephyr-nes`, `zephyr-sms`, `zephyr-zx` | A tone at the speed of each machine, with stops of up to 3 ms. The `zephyr` ones also compare the number of samples with the machine's time |
| SND-3 | `cocotb-audio: plays_samples`, `cocotb-audio: machine_with_stops` | |
| SND-4 | `cocotb-audio: codec_registers`, `zephyr-sound` | The model of the codec has only the registers that we use. Volume and turning it off are not tested |
| MEM-1 | `cocotb-sdram: random_data`, `isa-sdram`, `loader-boot: test_largest_image` | Includes the last bytes of the memory |
| MEM-2 | `tb_sdram_phy`, `cocotb-board` | Pin-level memory model at both extremes of the datasheet. Protocol assertions run in every simulation. ISE's pin delays are compared by hand |
| MEM-3 | `tb_sdram_phy` | An assertion in every simulation |
| MEM-4 | `cocotb-sdram: speed`, `cocotb-sdram: cache_keeps_lines` | |
| MEM-5 | `cocotb-sdram: changed_code`, `isa-sdram` | |
| DMA-1 | `cocotb-dma: random_rectangles`, `cocotb-dma: overlapping_rows`, `cocotb-dma: whole_memory`, `cocotb-dma: largest_sizes` | |
| DMA-2 | `cocotb-dma: waits_for_the_cpu`, `cocotb-dma: random_rectangles` | The CPU reads the destination before, during and after each copy |
| DMA-3 | `cocotb-dma: received_frames`, `cocotb-dma: sent_frames`, `cocotb-dma: sum_wraps`, `cocotb-eth: copy_engine_port` | The CPU uses the same buffers now and then |
| DMA-4 | `loader-zephyr-net` | Every answer is checked. `test_checksums` sends damaged frames and odd padding |
| MCH-1 | `lynx`, `lynx-core`, `c64`, `c64-core`, `nes`, `nes-core`, `sms`, `sms-core`, `zx`, `zx-core`, `cpu-65sc02`, `cpu-6502`, `cpu-z80` | Random programs. Registers and time after each instruction, every picture, the sound, and the memory at the end |
| MCH-2 | `cocotb-machine: play`, `zephyr-lynx`, `zephyr-c64`, `zephyr-nes`, `zephyr-sms`, `zephyr-zx`, `zx-files` | The `zephyr` ones with our driver, on the whole CPU subsystem. `zx-files` runs snapshots in each format on the Spectrum's core |
| MCH-3 | `cocotb-machine: play`, `lynx`, `c64`, `nes`, `sms`, `zx` | The last five print the speed of each program. LATE itself has no test |
| MCH-4 | `cocotb-machine: play` | The machine shows two pictures in turn |
| MCH-5 | `zephyr-games-lynx`, `zephyr-games-c64`, `zephyr-games-nes`, `zephyr-games-sms`, `zephyr-games-zx`, `archive`, `zx-files` | A script types on a USB keyboard: it finds the machine's demo, plays it, opens the menu and goes on. The picture is checked. `.prg` and `.t64` files and typing `LOAD ""` need the original ROMs, so they are only tried by hand |
| MCH-6 | `archive` | Archives from Python's own modules, then 1,500 damaged ones, with the address and undefined behaviour sanitizers |
| MCH-7 | `keymap` | Each sign is looked up in a drawing of the machine's own keyboard |
| USB-1 | `tb_usb_host_if` | |
| USB-2 | `cocotb-usb: reads_and_writes`, `cocotb-usb: chip_in_reset`, `cocotb-usb: interrupt`, `cocotb-usb: hub_lines` | |
| USB-3 | `zephyr-usb`, `zephyr-usb-full` | The model of the ISP1760 is ours, from its datasheet. It reports accesses and descriptors that the datasheet does not allow. A wrong reading of the datasheet would be in both, so only the real chip can prove this |
| USB-4 | `zephyr-usb`, `zephyr-usb-full` | FAT16 only. One packet in 100 and one interrupt in 32 are lost. The image is checked afterwards, by a program that does not use our driver |
| USB-5 | `zephyr-usb-unplug` | While it is read. A stick that is pulled out during a write can lose data, as on any computer |
| USB-6 | `zephyr-usb` | A check in the driver stops the build |
| USB-7 | `zephyr-input` | A low-speed keyboard, which also has an interface for volume keys |
| USB-8 | `zephyr-input`, `hid-pad` | `hid-pad` makes up gamepads with their values in random places |
| USB-9 | `hid-pad` | Damaged and random descriptions and reports, with the compiler's address and undefined behaviour sanitizers |
| ETH-1 | `pyuvm-eth`, `cocotb-eth: ten_megabit`, `tb_eth_mii_if` | The clocks drift through every alignment |
| ETH-2 | `pyuvm-eth`, `cocotb-eth: receive_sizes`, `cocotb-eth: preambles` | |
| ETH-3 | `pyuvm-eth`, `cocotb-eth: damaged_frames` | |
| ETH-4 | `pyuvm-eth`, `cocotb-eth: full_buffers`, `formal: fv_eth_rx` | |
| ETH-5 | `pyuvm-eth`, `cocotb-eth: receive_addresses` | |
| ETH-6 | `pyuvm-eth`, `cocotb-eth: transmit_sizes`, `cocotb-eth: transmit_gap`, `formal: fv_eth_tx` | |
| LDR-1 | `cocotb-board: network_then_zephyr`, `loader-boot: test_starts_zephyr` | |
| LDR-2 | `loader-flash-write`, `loader-flash-repair`, `loader-flash-full` | The real `g1flash`, also with lost, repeated, reordered and damaged packets |
| LDR-3 | `loader-boot: test_missing_or_damaged_image`, `loader-boot: test_largest_image` | |
| LDR-4 | `loader-boot: test_starts_without_network` | |
| LDR-5 | `loader-boot: test_crash_returns_to_loader`, `loader-boot: test_crash_loop_continues` | |
| LDR-6 | `loader-boot: test_flash_change_survives_reset`, `loader-flash-repair` | |
| LDR-7 | `loader-protocol: test_locked_flash_is_not_changed` | |
| LDR-8 | `loader-protocol: test_repeats_get_the_same_reply`, `loader-protocol: test_repeat_does_not_write_twice` | |
| LDR-9 | `loader-net: test_dhcp_and_arp`, `loader-net: test_link_local_address`, `loader-net: test_ping` | |
| LDR-10 | `loader-net: test_hostile_frames`, `loader-protocol: test_odd_packets` | |
| LDR-11 | `loader-net: test_phy`, `loader-net: test_renewal_and_new_link` | |

## Running it

```sh
source scripts/source_env.sh
make regress                           # everything, then writes STATUS.md
make cocotb-uart SEED=1 WAVES=1        # one suite, with a fixed seed and waveforms
make cocotb-uart TEST=overrun          # one test
make coverage                          # code coverage of the block tests, with the goal of 100%
python3 scripts/verification/inject_faults.py   # breaks the design on purpose
make loader-net                        # one loader suite
make lint lint-slang lint-c lint-scripts   # static checks
make formal                            # all but the slow proofs; make formal-wdt runs one
make formal-slow                       # the slow ones, for the copy engine
make cdc                               # clock crossings; make cdc-lynx is the same with the Lynx
make riscv-formal                      # the CPU against the instruction set, over an hour
make ise && make netlist               # starts the routed design in simulation
```

To add a proof, add a file to `verification/formal` and a line to `scripts/verification/run_formal.py`.

To add a block test, copy a folder in `verification/cocotb`, edit its short Makefile, and add its name to
`BLOCKS` in the top Makefile and to `SUITES` in `scripts/verification/regress.py`.

`cpu-6502`, `cpu-65sc02` and `cpu-z80` need the folders `6502`, `synertek65c02` and `z80` of the SingleStepTests
collection, with one test per line, in `$CPU_TESTS`. `fruitjam-emu` has them in `testdata`. The recorded programs of the
Z80 come from `verification/machine/z80gen`.

`lynx` and `lynx-core` use recordings in `verification/machine/traces`. The program in `verification/machine/lynxgen`
writes them with `fruitjam-emu`, and needs Rust. It can also record a whole game with random keys, from a cartridge
image of your own. Such a recording is not part of the project. To make one and run it:

```sh
python3 scripts/tools/asm65.py sw/lynx_boot/boot.s boot.bin --base 0xFE00 --size 512
(cd verification/machine/lynxgen && cargo run --release -- game <image> <path>/boot.bin 20 <path>/game.rec)
make lynx && $BUILD/lynx/lynx +slow game.rec
```

`c64` and `c64-core` are the same for the Commodore 64, with `verification/machine/c64gen`. For a game it needs a folder
with the three ROMs, and a `.prg` or `.crt` file.

`nes` and `nes-core` are the same for the NES, with `verification/machine/nesgen`. There is one recording for each of the
14 boards. For a game it needs a `.nes` file.

`sms` and `sms-core` are the same for the Master System, with `verification/machine/smsgen`. There are two recordings for
each of the four models. For a game it needs a `.sms`, `.gg` or `.sg` file.

`zx` and `zx-core` are the same for the ZX Spectrum, with `verification/machine/zxgen`. Odd recordings are a 128K, and the
last two are long enough for FLASH. The emulator has only the CPU and the sound chip in them. The map of the memory, the
waiting and the picture are a model in `zxgen`, because the emulator draws at the end of a frame. For a session with an
original ROM, `game` needs the ROM and also takes a tape. Without a tape, it checks after every frame that the whole
emulator has the same registers as the model.

## Expected failures

Three official instruction tests fail for known reasons. The runner reports an error if one starts
passing.

| Test | Reason |
|---|---|
| `rv32ui-ma_data` | Misaligned accesses trap, which RISC-V allows |
| `rv32ui-fence`, `rv32ui-fence_i` | Hazard3 traps on fences whose reserved fields are set. RISC-V says to ignore those fields, but compilers never set them. Our `fence_legal` test covers the normal forms |

## Known gaps

- Nothing has run on a real G1.
- ISE does not check the timing of the pins against the other chips. The Ethernet and flash pins were compared with
  their datasheets by hand.
- Simulation uses `prim_generic`. The Xilinx clock and RAM versions are only synthesised, so their
  behaviour is not simulated.
- The proof of the Ethernet crossings models a synchronizer that settles at random after one or two clocks. It does not
  show how often a real one fails to settle at all; two stages at 25 MHz make that very rare.
- Hazard3 is third-party. We rely on its own verification, riscv-tests and riscv-formal. riscv-formal found one fault,
  in the [specification](../spec/README.md#cpu-limits), that compiled programs do not meet.
- Interrupts at awkward moments are only covered by Zephyr running, not by a directed CPU test.
- The recorded interrupt programs of the 6502 and Z80 come from a model of ours, not from a real chip.
- The regression runs only random programs on the Lynx. Three games were compared by hand.
- The same holds for the C64, with one game. The game uses no cartridge.
- And for the NES, with three games on three of its boards. The other boards have only run random programs.
- The Master System has run three games. The Game Gear, the SG-1000 and 50 Hz have only run random programs.
- The ZX Spectrum has run the original ROMs and loaded one game. Its effects in the middle of a line have only been
  compared with our own model.
- The machines can be no better than the emulator that they are compared with. The C64's sound filter is only compared
  with its own model.
- `cocotb-machine` has the Lynx in it. The keyboard registers are only tested by `zephyr-c64`, with one key.
- There is no code coverage of Hazard3, of the machines, of the board-level wrappers and pins, or of how `pano_soc.sv` connects
  the blocks. The goal of 100% is for the blocks alone.
- The machines, the display, the sound and the pins of the SDRAM have no formal proofs.
- The routed design is simulated without its delays, as ISE checks those, and without a machine. It starts the loader
  and gets a network address, but does not run Zephyr.
- The PHY model covers only the registers that find the PHY and its link.
- Two loaders on one network, and long sessions of many hours, are not tested.
