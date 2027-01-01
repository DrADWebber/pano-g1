# Verification status

Written by `make regress`. Do not edit by hand. The approach and known gaps are in the
[verification plan](README.md).

**98 of 98 suites passed.**

| | |
|---|---|
| Random seeds | 10, starting at 20270201 |
| Verilator | 5.054 |
| Python | 3.14.11 |
| RISC-V GCC | 15.2.0 |
| Zephyr | 4.5.1 |

| Suite | Method | Result | Details | Command |
|---|---|---|---|---|
| Lint | Verilator, all warnings | PASS | 34 of 34 configurations | `make lint` |
| Lint, second tool | slang | PASS | 34 of 34 configurations | `make lint-slang` |
| Loader and firmware code | cppcheck and GCC's analyzer | PASS |  | `make lint-c` |
| Scripts | ruff and shellcheck | PASS |  | `make lint-scripts` |
| Style | Verible, lowRISC rules | PASS |  | `make style` |
| Registers and requirements | Cross-checks of documents and sources | PASS | 70 of 70 requirements have tests | `make docs-check` |
| Formal proofs | SymbiYosys, several engines | PASS | 23 of 23 proofs, 10 slow ones only on request | `make formal` |
| Code coverage of the block tests | Verilator | PASS | 100% of 19701 points, 865 more waived for 52 reasons | `make coverage` |
| Clock crossings | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc` |
| Clock crossings with the Lynx | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc-lynx` |
| Clock crossings with the C64 | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc-c64` |
| Clock crossings with the NES | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc-nes` |
| Clock crossings with the Master System | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc-sms` |
| Clock crossings with the ZX Spectrum | Yosys and our own check | PASS | 20 listed crossings, 7 reset synchronizers, 20 synchronized signals, 0 errors | `make cdc-zx` |
| Synthesis and size | Yosys | PASS | 9186 of 29504 LUTs, 3779 of 29504 flip-flops, 34 of 36 block RAMs, 4 of 36 multipliers | `make synth` |
| Place, route, pins and timing | Xilinx ISE | PASS | timing met on xc3s1600e-fg320-4, 26.325MHz of 25 MHz needed | `make ise` |
| Routed design starting up | SystemVerilog testbench on ISE's netlist | PASS | 0 errors, 188 SDRAM reads, 3000 writes | `make netlist` |
| USB bridge | SystemVerilog testbench | PASS |  | `make tb_usb_host_if` |
| Ethernet pins | SystemVerilog testbench | PASS |  | `make tb_eth_mii_if` |
| SDRAM controller and pins | SystemVerilog testbench | PASS |  | `make tb_sdram_phy` |
| VGA, clocks and idle pins | SystemVerilog testbench | PASS |  | `make tb_pano_g1_top` |
| Bus fabric | cocotb | PASS | 3 of 3 tests, 10 seeds | `make cocotb-fabric` |
| Caches and SDRAM | cocotb | PASS | 7 of 7 tests, 10 seeds | `make cocotb-sdram` |
| Display | cocotb | PASS | 6 of 6 tests, 10 seeds | `make cocotb-disp` |
| Sound | cocotb | PASS | 5 of 5 tests, 10 seeds | `make cocotb-audio` |
| USB block | cocotb | PASS | 6 of 6 tests, 10 seeds | `make cocotb-usb` |
| Copy engine | cocotb | PASS | 11 of 11 tests, 10 seeds | `make cocotb-dma` |
| Timer | cocotb | PASS | 8 of 8 tests, 10 seeds | `make cocotb-timer` |
| GPIO | cocotb | PASS | 4 of 4 tests, 10 seeds | `make cocotb-gpio` |
| UART | cocotb | PASS | 14 of 14 tests, 10 seeds | `make cocotb-uart` |
| SPI | cocotb | PASS | 7 of 7 tests, 10 seeds | `make cocotb-spi` |
| Watchdog | cocotb | PASS | 7 of 7 tests, 10 seeds | `make cocotb-wdt` |
| Ethernet MAC | cocotb | PASS | 18 of 18 tests, 10 seeds | `make cocotb-eth` |
| Ethernet MAC, random traffic | pyuvm | PASS | 1 of 1 tests, functional coverage 30/30, 10 seeds | `make pyuvm-eth` |
| UART, random traffic | pyuvm | PASS | 2 of 2 tests, functional coverage 26/26, 10 seeds | `make pyuvm-uart` |
| UART, loopback | SystemVerilog UVM | PASS | checked 165 bytes and 47 scratch reads | `make uvm-uart` |
| CPU instructions from block RAM | riscv-tests | PASS | pass=50 xfail=3 fail=0 | `make isa-ram` |
| CPU instructions from SDRAM | riscv-tests | PASS | pass=50 xfail=3 fail=0 | `make isa-sdram` |
| 6502 for the machines | SingleStepTests, recorded programs | PASS | 256000 of 256000 instructions | `make cpu-6502` |
| 65SC02 for the machines | SingleStepTests, recorded programs | PASS | 256000 of 256000 instructions | `make cpu-65sc02` |
| Z80 for the machines | SingleStepTests, recorded programs | PASS | 160400 of 160400 instructions | `make cpu-z80` |
| Atari Lynx without its memory | Recordings of an emulator | PASS | 12 of 12 programs | `make lynx-core` |
| Atari Lynx on the SDRAM | Recordings of an emulator | PASS | 12 of 12 programs | `make lynx` |
| Commodore 64 without its memory | Recordings of an emulator | PASS | 16 of 16 programs | `make c64-core` |
| Commodore 64 on the SDRAM | Recordings of an emulator | PASS | 16 of 16 programs | `make c64` |
| NES without its memory | Recordings of an emulator | PASS | 28 of 28 programs | `make nes-core` |
| NES on the SDRAM | Recordings of an emulator | PASS | 28 of 28 programs | `make nes` |
| Master System without its memory | Recordings of an emulator | PASS | 16 of 16 programs | `make sms-core` |
| Master System on the SDRAM | Recordings of an emulator | PASS | 16 of 16 programs | `make sms` |
| ZX Spectrum without its memory | Recordings of an emulator | PASS | 16 of 16 programs | `make zx-core` |
| ZX Spectrum on the SDRAM | Recordings of an emulator | PASS | 16 of 16 programs | `make zx` |
| ZX Spectrum's tapes and snapshots | C++ simulation | PASS | 157 of 157 files | `make zx-files` |
| Machine, its registers and picture | cocotb | PASS | 2 of 2 tests, 10 seeds | `make cocotb-machine` |
| Synthesis and size with the Lynx | Yosys | PASS | 16937 of 29504 LUTs, 6437 of 29504 flip-flops, 36 of 36 block RAMs, 12 of 36 multipliers | `make synth-lynx` |
| Synthesis and size with the C64 | Yosys | PASS | 16142 of 29504 LUTs, 6622 of 29504 flip-flops, 36 of 36 block RAMs, 10 of 36 multipliers | `make synth-c64` |
| Synthesis and size with the NES | Yosys | PASS | 14901 of 29504 LUTs, 5874 of 29504 flip-flops, 36 of 36 block RAMs, 5 of 36 multipliers | `make synth-nes` |
| Synthesis and size with the Master System | Yosys | PASS | 14030 of 29504 LUTs, 5381 of 29504 flip-flops, 36 of 36 block RAMs, 6 of 36 multipliers | `make synth-sms` |
| Synthesis and size with the ZX Spectrum | Yosys | PASS | 12883 of 29504 LUTs, 5187 of 29504 flip-flops, 36 of 36 block RAMs, 5 of 36 multipliers | `make synth-zx` |
| Zephyr hello world | C++ simulation | PASS | PASS after 141616 cycles | `make zephyr-hello` |
| Zephyr panel sample | C++ simulation | PASS | PASS after 458285 cycles | `make zephyr-panel` |
| Zephyr screen sample | C++ simulation | PASS | picture correct, with 2044 pixels of text | `make zephyr-screen` |
| Zephyr sound sample | C++ simulation | PASS | PASS after 5164663 cycles | `make zephyr-sound` |
| Archives | Against Python's, sanitizers | PASS | 454 of 454 archives, and 1500 damaged ones did no harm, 10 seeds | `make archive` |
| Keys for each machine | C test | PASS | 173 of 173 checks | `make keymap` |
| Zephyr, games on lynx | C++ simulation | PASS | the machine's picture is right | `make zephyr-games-lynx` |
| Zephyr, games on c64 | C++ simulation | PASS | the machine's picture is right | `make zephyr-games-c64` |
| Zephyr, games on nes | C++ simulation | PASS | the machine's picture is right | `make zephyr-games-nes` |
| Zephyr, games on sms | C++ simulation | PASS | the machine's picture is right | `make zephyr-games-sms` |
| Zephyr, games on zx | C++ simulation | PASS | the machine's picture is right | `make zephyr-games-zx` |
| Gamepad reports | Random tests, sanitizers | PASS | 4513 of 4513 checks, 10 seeds | `make hid-pad` |
| Zephyr, keyboard and gamepads | C++ simulation | PASS | 14 changes of keys and buttons, 10 seeds | `make zephyr-input` |
| Zephyr, fast memory stick | C++ simulation | PASS | 6 files read, one written, 10 seeds | `make zephyr-usb` |
| Zephyr, slow memory stick | C++ simulation | PASS | 6 files read, one written, 10 seeds | `make zephyr-usb-full` |
| Zephyr, stick pulled out | C++ simulation | PASS | 6 files read, one written, 10 seeds | `make zephyr-usb-unplug` |
| Zephyr terminal sample | C++ simulation | PASS | the terminal shows what was printed | `make zephyr-terminal` |
| Zephyr starting the Lynx | C++ simulation | PASS | the machine's picture is right | `make zephyr-lynx` |
| Zephyr starting the Commodore 64 | C++ simulation | PASS | the machine's picture is right | `make zephyr-c64` |
| Zephyr starting the NES | C++ simulation | PASS | the machine's picture is right | `make zephyr-nes` |
| Zephyr starting the Master System | C++ simulation | PASS | the machine's picture is right | `make zephyr-sms` |
| Zephyr starting the ZX Spectrum | C++ simulation | PASS | the machine's picture is right | `make zephyr-zx` |
| Terminal text and sequences | Python and C | PASS | 8 of 8 tests | `make terminal` |
| Zephyr on the pins | cocotb | PASS | 1 of 1 tests | `make cocotb-soc` |
| Loader and Zephyr on the whole chip | cocotb | PASS | 1 of 1 tests | `make cocotb-board` |
| Loader: network | C++ simulation | PASS | 8 of 8 tests | `make loader-net` |
| Loader: starting Zephyr | C++ simulation | PASS | 12 of 12 tests | `make loader-boot` |
| Loader: Zephyr's network | C++ simulation | PASS | 6 of 6 tests | `make loader-zephyr-net` |
| Loader: flash protocol | C++ simulation | PASS | 8 of 8 tests | `make loader-protocol` |
| Loader: writing the flash | g1flash on a simulated G1 | PASS | 3 of 3 tests | `make loader-flash-write` |
| Loader: interrupted writes | g1flash on a simulated G1 | PASS | 2 of 2 tests | `make loader-flash-repair` |
| Loader: whole flash at full size | g1flash on a simulated G1 | PASS | 2 of 2 tests | `make loader-flash-full` |
| Kernel: common services | Zephyr test | PASS | 79 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-common` |
| Kernel: interrupts and threads | Zephyr test | PASS | 11 passed, 0 failed, 1 skipped by Zephyr | `make zephyr-test-context` |
| Kernel: timers | Zephyr test | PASS | 103 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-timer.timer_api` |
| Kernel: scheduler | Zephyr test | PASS | 21 passed, 0 failed, 8 skipped by Zephyr | `make zephyr-test-sched.schedule_api` |
| Kernel: semaphores | Zephyr test | PASS | 32 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-semaphore.semaphore` |
| Kernel: mutexes | Zephyr test | PASS | 26 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-mutex.mutex_api` |
| Kernel: queues | Zephyr test | PASS | 23 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-queue` |
| Kernel: message queues | Zephyr test | PASS | 21 passed, 0 failed, 0 skipped by Zephyr | `make zephyr-test-msgq.msgq_api` |
