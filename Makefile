# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
#
# Pano Logic G1. Run "source scripts/source_env.sh" first, then "make help".

BUILD     ?= build
override BUILD := $(abspath $(BUILD))
export BUILD
JOBS      ?= 4
VERILATOR ?= verilator
VERIBLE   ?= verible-verilog-lint
SV2V      ?= sv2v
YOSYS     ?= yowasp-yosys
CROSS     ?= riscv64-unknown-elf-

# Filelists. "files" drops the +incdir lines, for use as prerequisites.
flist = $(foreach f,$(1),-f filelist/$(f).f)
files = $(foreach f,$(1),$(shell grep -vE '^(\+|//|$$)' filelist/$(f).f))
incs  = $(foreach f,$(1),$(shell sed -n 's/^+incdir+//p' filelist/$(f).f))

SIM_LISTS := hazard3 pano_soc prim_generic
TOP_LISTS := $(SIM_LISTS) pano_g1_top
S3E_LISTS := hazard3 pano_soc prim_xilinx_s3e pano_g1_top
OUR_RTL   := $(filter-out rtl/vendor/%,$(call files,$(TOP_LISTS) prim_xilinx_s3e))
VLT       := verification/lint/pano_g1.vlt

TBS       := tb_usb_host_if tb_eth_mii_if tb_sdram_phy tb_pano_g1_top
BLOCKS    := fabric timer gpio uart eth spi wdt sdram dma disp machine audio usb
RAND_INIT := --x-assign unique --x-initial unique

.PHONY: help lint lint-slang lint-c lint-scripts formal formal-slow riscv-formal cdc netlist style sim $(TBS) cocotb $(BLOCKS:%=cocotb-%) cocotb-soc cocotb-board \
        pyuvm-uart pyuvm-eth uvm-uart isa \
        zephyr zephyr-hello zephyr-panel zephyr-tests regress synth ise clean
.DELETE_ON_ERROR:

help:
	@echo "Static:   lint lint-slang lint-c lint-scripts style docs-check cdc formal formal-slow riscv-formal"
	@echo "Tests:    sim cocotb cocotb-soc cocotb-board pyuvm-uart pyuvm-eth uvm-uart isa zephyr zephyr-tests terminal"
	@echo "Machines: cpu-6502 cpu-65sc02 cpu-z80 lynx-core lynx c64-core c64 nes-core nes sms-core sms zx-core zx zx-files"
	@echo "Coverage: coverage     code coverage of the block tests"
	@echo "Loader:   loader       builds it; loader-net, -boot, -protocol, -flash-write, -flash-repair, -flash-full"
	@echo "Docs:     registers    writes docs/spec/registers.md"
	@echo "All:      regress      runs every check and writes docs/vplan/STATUS.md"
	@echo "FPGA:     synth        converts to Verilog and estimates the size"
	@echo "          ise          places and routes with Xilinx ISE and writes a bitstream"
	@echo "          netlist      starts the routed design in simulation, after ise"
	@echo "Options:  SEED=n  WAVES=1  COV=1  TEST=name (cocotb and pyuvm)"

# Static checks

lint:
	python3 scripts/verification/run_lint.py verilator --jobs $(JOBS)

lint-slang:
	python3 scripts/verification/run_lint.py slang --jobs $(JOBS)

# The loader reads packets from the network, so it also goes through the compiler's analyzer. Reading
# address 0 is deliberate: RAM starts there.

ANALYZE := -fanalyzer -Wconversion -Wno-analyzer-null-dereference

lint-c:
	cppcheck --quiet --error-exitcode=1 --std=c11 --platform=unix32 --inline-suppr \
	  --enable=warning,style,performance,portability --suppress=unusedStructMember --suppress=constParameterCallback \
	  '-D__aligned(x)=' '-DLISTIFY(...)=' -Isw/loader sw/loader $(shell find sw/zephyr -name '*.c')
	@mkdir -p $(BUILD)/analyze
	for f in $(filter %.c,$(LOADER_SRC)); do $(CROSS)gcc $(LOADER_CFLAGS) $(ANALYZE) -c $$f \
	  -o $(BUILD)/analyze/$$(basename $$f).o || exit 1; done

lint-scripts:
	ruff check --no-cache .
	shellcheck -x -e SC1091 $(shell find scripts sw verification -name '*.sh' -not -name local_env.sh)

# Proofs

formal:
	python3 scripts/verification/run_formal.py --jobs $(JOBS)

# The proofs that take over ten minutes each. Not in the regression.
formal-slow:
	python3 scripts/verification/run_formal.py --slow --jobs 3

# The CPU against the RISC-V instruction set. It takes over an hour, so it is not in the regression.
riscv-formal:
	python3 scripts/verification/run_riscv_formal.py --jobs $(JOBS) --depth 12 --timeout 1800

# Every path between clocks must go through a synchronizer or be on the list in the script.
cdc:
	python3 scripts/verification/check_cdc.py $(if $(MACHINE),--machine $(MACHINE_$(MACHINE)))

cdc-%:
	$(MAKE) cdc MACHINE=$*

formal-%:
	python3 scripts/verification/run_formal.py $*

style:
	$(VERIBLE) --rules_config=verification/lint/verible.rules $(OUR_RTL) \
	  $(wildcard verification/tb/*.sv verification/sva/*.sv verification/uvm/*/*.sv)

# docs/spec/registers.md comes from docs/spec/pano_soc.rdl. "docs-check" fails if it is out of date, if the
# addresses differ from the RTL or the software, if a requirement has no test, or if a file has no licence line.

.PHONY: registers docs-check
registers:
	python3 scripts/tools/registers.py

docs-check:
	python3 scripts/tools/registers.py --check
	python3 scripts/verification/check_plan.py
	python3 scripts/verification/check_headers.py

# SystemVerilog testbenches

sim: $(TBS)

$(TBS):
	@mkdir -p $(BUILD)/$@
	$(VERILATOR) --binary --timing --assert -Wall -Wno-fatal -Wno-BLKSEQ -CFLAGS -fcoroutines \
	  --top-module $@ --Mdir $(BUILD)/$@ -o $@ $(VLT) $(call flist,$(TOP_LISTS) sva) \
	  verification/models/sdram_model.sv verification/models/lpddr_pins.sv \
	  verification/tb/$@.sv > $(BUILD)/$@/build.log 2>&1 || (cat $(BUILD)/$@/build.log; exit 1)
	$(BUILD)/$@/$@

# The CPUs of the emulated machines: recorded instructions, every bus cycle of each, and then programs with
# interrupts. CPU_TESTS has the folders "6502", "synertek65c02" and "z80" of the SingleStepTests
# collection.

.PHONY: cpu-6502 cpu-65sc02 cpu-z80
cpu-6502:   CPU_PARAMS := -GCmos=0
cpu-6502:   CPU_SUITE  := 6502
cpu-65sc02: CPU_PARAMS := -GCmos=1
cpu-65sc02: CPU_SUITE  := synertek65c02
cpu-6502 cpu-65sc02:
	@mkdir -p $(BUILD)/$@
	$(VERILATOR) --cc --exe --build -O3 --public-flat-rw -Wno-fatal $(CPU_PARAMS) rtl/machine/cpu_65xx.sv \
	  --top-module cpu_65xx --Mdir $(BUILD)/$@ $(abspath verification/machine/cpu_65xx_main.cpp) \
	  -CFLAGS "-std=c++17 -O2" -o $@ > $(BUILD)/$@/build.log 2>&1 || (tail -40 $(BUILD)/$@/build.log; exit 1)
	gzip -dc verification/machine/traces/$(@:cpu-%=%).txt.gz > $(BUILD)/$@/traces.txt
	$(BUILD)/$@/$@ +trace $(BUILD)/$@/traces.txt
	printf '%s\n' 0 1 2 3 4 5 6 7 8 9 a b c d e f | xargs -P $(JOBS) -I{} \
	  sh -c '$(BUILD)/$@/$@ $(CPU_TESTS)/$(CPU_SUITE)/{}?.jsonl' > $(BUILD)/$@/results.txt \
	  || (cat $(BUILD)/$@/results.txt; exit 1)
	@awk '/^RESULT/ {pass += $$2; all += $$4} END {print "RESULT", pass, "of", all, "instructions"}' \
	  $(BUILD)/$@/results.txt

cpu-z80:
	@mkdir -p $(BUILD)/$@
	$(VERILATOR) --cc --exe --build -O3 --public-flat-rw -Wno-fatal rtl/machine/cpu_z80.sv \
	  --top-module cpu_z80 --Mdir $(BUILD)/$@ $(abspath verification/machine/cpu_z80_main.cpp) \
	  -CFLAGS "-std=c++17 -O2" -o $@ > $(BUILD)/$@/build.log 2>&1 || (tail -40 $(BUILD)/$@/build.log; exit 1)
	gzip -dc verification/machine/traces/z80.txt.gz > $(BUILD)/$@/traces.txt
	$(BUILD)/$@/$@ +trace $(BUILD)/$@/traces.txt
	cd $(CPU_TESTS)/z80 && find . -name '*.jsonl' -print0 | xargs -0 -P $(JOBS) -n 40 $(BUILD)/$@/$@ \
	  > $(BUILD)/$@/results.txt || (grep FAIL $(BUILD)/$@/results.txt; exit 1)
	@awk '/^RESULT/ {pass += $$2; all += $$4} END {print "RESULT", pass, "of", all, "instructions"}' \
	  $(BUILD)/$@/results.txt

# The emulated machines against recordings of the emulator, first with free use of their memory and then with a busy
# one. lynx-core and so on have only the machine. lynx and so on have the cache, the picture's buffers and the SDRAM
# controller as well.

MACHINES     := lynx c64 nes sms zx
MACHINE_RUNS := $(MACHINES) $(MACHINES:%=%-core)
.PHONY: $(MACHINE_RUNS)
$(MACHINE_RUNS): NAME = $(@:%-core=%)
$(MACHINES): MACHINE_TOP = $@_tb
$(MACHINES): MACHINE_DEF = -D$(shell echo $@ | tr a-z A-Z)_SDRAM
$(MACHINES:%=%-core): MACHINE_TOP = $(NAME)_core
$(MACHINE_RUNS): RUNS = $(patsubst verification/machine/traces/%.gz,%,$(wildcard verification/machine/traces/$(NAME)-*.bin.gz))
$(MACHINE_RUNS):
	@mkdir -p $(BUILD)/$@
	$(VERILATOR) --cc --exe --build -j 4 -O3 --assert -Wno-fatal --x-assign unique --x-initial unique \
	  $(VLT) verification/lint/$(NAME)_public.vlt $(call flist,$(SIM_LISTS) sva) verification/models/sdram_model.sv \
	  verification/tb/$(NAME)_tb.sv --top-module $(MACHINE_TOP) --Mdir $(BUILD)/$@ \
	  $(abspath verification/machine)/$(NAME)_main.cpp -CFLAGS "-std=c++17 -O2 $(MACHINE_DEF)" \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O1 OPT_GLOBAL=-O2" -o $@ > $(BUILD)/$@/build.log 2>&1 || (tail -40 $(BUILD)/$@/build.log; exit 1)
	@for t in $(RUNS); do gzip -dc verification/machine/traces/$$t.gz > $(BUILD)/$@/$$t || exit 1; done
	printf '%s\n' $(RUNS:%="$(BUILD)/$@/%") $(RUNS:%="+slow $(BUILD)/$@/%") | xargs -P $(JOBS) -L 1 \
	  $(BUILD)/$@/$@ > $(BUILD)/$@/results.txt || (cat $(BUILD)/$@/results.txt; exit 1)
	@grep "clocks per" $(BUILD)/$@/results.txt
	@awk '/^RESULT/ {pass += $$2; all += $$4} END {print "RESULT", pass, "of", all, "programs"}' $(BUILD)/$@/results.txt

# Tapes and snapshots of a Spectrum, as our driver reads them. The core then runs what it made of a snapshot.

.PHONY: zx-files
zx-files:
	@mkdir -p $(BUILD)/$@
	$(VERILATOR) --cc --exe --build -j 4 -O3 --assert -Wno-fatal --x-assign unique --x-initial unique \
	  --public-flat-rw $(VLT) $(call flist,$(SIM_LISTS) sva) --top-module zx_core --Mdir $(BUILD)/$@ \
	  $(abspath verification/machine/zx_files_main.cpp) $(abspath sw/zephyr/drivers/zx_files.c) \
	  $(abspath sw/zephyr/drivers/archive.c) \
	  -CFLAGS "-I$(abspath sw/zephyr/drivers) -O1 -fsanitize=address,undefined" \
	  -LDFLAGS "-fsanitize=address,undefined" -o $@ > $(BUILD)/$@/build.log 2>&1 || (tail -40 $(BUILD)/$@/build.log; exit 1)
	$(BUILD)/$@/$@ $(or $(SEED),1)

# Descriptions and reports of USB gamepads, as our driver reads them

.PHONY: hid-pad
hid-pad:
	@mkdir -p $(BUILD)/$@
	cc -std=c11 -O1 -g -Wall -Wextra -Wconversion -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	  -c sw/zephyr/drivers/hid_pad.c -o $(BUILD)/$@/hid_pad.o
	c++ -std=c++17 -O1 -g -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=all -Isw/zephyr/drivers \
	  verification/usb/hid_pad_test.cpp $(BUILD)/$@/hid_pad.o -o $(BUILD)/$@/$@
	$(BUILD)/$@/$@ $(or $(SEED),1) || (echo "FAIL $@/run: a wrong result, or the sanitizers stopped it"; exit 1)

# What a keyboard and gamepads are to each machine

.PHONY: keymap
keymap:
	@mkdir -p $(BUILD)/$@
	cc -std=c11 -O1 -g -Wall -Wextra -Wconversion -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	  -Iverification/games/zephyr_stub -Isw/zephyr/include -Isw/zephyr/games/src verification/games/keymap_test.c \
	  sw/zephyr/games/src/keymap.c -o $(BUILD)/$@/$@
	$(BUILD)/$@/$@

# Archives, as our reader opens them, against those of Python

.PHONY: archive
archive:
	@mkdir -p $(BUILD)/$@
	cc -std=c11 -O1 -g -Wall -Wextra -Wconversion -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	  -c sw/zephyr/drivers/archive.c -o $(BUILD)/$@/archive.o
	c++ -std=c++17 -O1 -g -Wall -Wextra -fsanitize=address,undefined -fno-sanitize-recover=all -Isw/zephyr/drivers \
	  verification/archive/archive_main.cpp $(BUILD)/$@/archive.o -o $(BUILD)/$@/$@
	python3 scripts/verification/check_archives.py $(BUILD)/$@/$@ $(BUILD)/$@/files $(or $(SEED),1)

# cocotb and pyuvm

cocotb: $(BLOCKS:%=cocotb-%)

$(BLOCKS:%=cocotb-%): cocotb-%:
	$(MAKE) -C verification/cocotb/$*

cocotb-soc: $(BUILD)/zephyr/panel.hex
	$(MAKE) -C verification/cocotb/soc FIRMWARE=$(abspath $<)

# The whole FPGA design with the loader and Zephyr in its simulated flash

$(BUILD)/board/flash.bin: $(BUILD)/zephyr/hello.hex $(wildcard verification/loader/*.py) scripts/tools/make_image.py
	@mkdir -p $(@D)
	PYTHONPATH=scripts/tools:scripts/tools/g1flash:verification/loader python3 -c \
	  "import g1, pathlib; pathlib.Path('$@').write_bytes(g1.flash_contents( \
	   pathlib.Path('$(BUILD)/zephyr/hello/zephyr/zephyr.bin').read_bytes()))"

cocotb-board: $(BUILD)/loader/loader_sim.hex $(BUILD)/board/flash.bin
	$(MAKE) -C verification/cocotb/board ROM=$(word 1,$^) FLASH=$(word 2,$^)

pyuvm-uart pyuvm-eth: pyuvm-%:
	$(MAKE) -C verification/pyuvm/$*

# Code coverage of the block tests, from separate builds. The goal is 100%, apart from the waivers.

COV_RUNS := $(BLOCKS:%=cov-cocotb-%) cov-pyuvm-uart cov-pyuvm-eth

.PHONY: coverage $(COV_RUNS)
coverage: $(COV_RUNS)
	python3 scripts/verification/coverage_report.py --waivers verification/coverage_waivers.toml \
	  $(COV_RUNS:%=$(BUILD)/coverage/%.dat) > $(BUILD)/coverage/report.txt; status=$$?; cat $(BUILD)/coverage/report.txt; exit $$status

$(COV_RUNS): cov-%:
	@mkdir -p $(BUILD)/coverage
	$(MAKE) -C verification/$(subst -,/,$*) COV=1 \
	  COV_FILE=$(BUILD)/coverage/$@.dat > $(BUILD)/coverage/$@.log 2>&1

# SystemVerilog UVM. The library is large, so the build takes about a minute.

UVM_SRC := verification/uvm/uart/apb_if.sv verification/uvm/uart/uart_uvm_pkg.sv \
           verification/uvm/uart/tb_uart_uvm.sv

$(BUILD)/uvm_uart/tb: $(call files,$(SIM_LISTS)) $(UVM_SRC)
	@mkdir -p $(@D)
	$(VERILATOR) --binary --timing --assert -j $(JOBS) $(RAND_INIT) -Wno-fatal -Wno-lint -Wno-style \
	  -CFLAGS "-fcoroutines -O0" +incdir+$(UVM_HOME)/src +define+UVM_NO_DPI \
	  $(UVM_HOME)/src/uvm_pkg.sv $(VLT) $(call flist,$(SIM_LISTS)) verification/sva/fifo_props.sv \
	  $(UVM_SRC) --top-module tb_uart_uvm --Mdir $(@D) -o tb > $(@D)/build.log 2>&1 \
	  || (tail -40 $(@D)/build.log; exit 1)

uvm-uart: $(BUILD)/uvm_uart/tb
	$< +verilator+seed+$(or $(SEED),1) +verilator+rand+reset+2 | tee $(<D)/run.log
	@grep -q "UVM TEST PASSED" $(<D)/run.log

# Fast C++ simulation of the CPU subsystem

# sim_soc starts in the SDRAM, as Zephyr does. sim_soc_ram starts in the block RAM.

SIM_SOC     := $(BUILD)/sim_soc/sim_soc
SIM_SOC_RAM := $(BUILD)/sim_soc_ram/sim_soc
SIM_SOC_MACHINES := $(MACHINES:%=$(BUILD)/sim_soc_%/sim_soc)

SIM_PERIPH := $(addprefix rtl/periph/,vga_ctrl.sv periph_rst_seq.sv usb_host_if.sv)

$(SIM_SOC):     SIM_PARAMS :=
$(SIM_SOC_RAM): SIM_PARAMS := -GBootAddr=0
$(SIM_SOC_MACHINES): SIM_PARAMS = -GMachine=$(MACHINE_$(@:$(BUILD)/sim_soc_%/sim_soc=%))

$(SIM_SOC) $(SIM_SOC_RAM) $(SIM_SOC_MACHINES): $(call files,$(SIM_LISTS) sva) \
                           verification/tb/pano_soc_sim.sv $(SIM_PERIPH) $(wildcard verification/sim/*.h) \
                           verification/models/codec_model.sv verification/models/sdram_model.sv verification/sim/sim_main.cpp $(VLT)
	@mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --assert $(RAND_INIT) -Wall -Wno-fatal \
	  $(SIM_PARAMS) $(VLT) $(call flist,$(SIM_LISTS) sva) verification/models/sdram_model.sv \
	  verification/models/codec_model.sv $(SIM_PERIPH) verification/tb/pano_soc_sim.sv \
	  --top-module pano_soc_sim --Mdir $(@D) $(abspath verification/sim/sim_main.cpp) \
	  -CFLAGS "-std=c++17 -O2" -o sim_soc > $(@D)/build.log 2>&1 \
	  || (tail -40 $(@D)/build.log; exit 1)

# The network flash loader. Real hardware uses loader.hex. In loader_sim.hex, time passes 100 times
# faster; everything else is the same.

LOADER_SRC := $(addprefix sw/loader/,start.S main.c flash.c net.c tnp.c)
LOADER_CFLAGS := -march=rv32imc_zicsr_zifencei -mabi=ilp32 -Os -std=c11 -Wall -Wextra -Werror \
  -ffreestanding -fno-delete-null-pointer-checks -fno-tree-loop-distribute-patterns \
  -ffunction-sections -nostdlib -Wl,--gc-sections -Wl,--no-warn-rwx-segments

$(BUILD)/loader/loader_sim.elf: LOADER_CFLAGS += -DTICKS_PER_MS=250u -DWDT_BITS=21u

.PHONY: loader
.PRECIOUS: $(BUILD)/loader/%.elf
loader: $(BUILD)/loader/loader.hex $(BUILD)/loader/loader_sim.hex

$(BUILD)/loader/%.elf: $(LOADER_SRC) $(wildcard sw/loader/*.h) sw/loader/link.ld Makefile
	@mkdir -p $(@D)
	$(CROSS)gcc $(LOADER_CFLAGS) -T sw/loader/link.ld $(LOADER_SRC) -o $@
	$(CROSS)size $@

$(BUILD)/loader/%.hex: $(BUILD)/loader/%.elf scripts/tools/bin2hex.py
	$(CROSS)objcopy -O binary $< $(@:.hex=.bin)
	python3 scripts/tools/bin2hex.py --size 8192 $(@:.hex=.bin) $(@:.hex=)

# The CPU subsystem running the loader, with the flash chip and a network socket

# sim_g1_fast leaves out the assertions, for the long tests.

MODELS      := rtl/periph/vga_ctrl.sv verification/models/spi_flash.sv verification/models/phy_mdio.sv \
               verification/models/sdram_model.sv
SIM_G1      := $(BUILD)/sim_g1/sim_g1
SIM_G1_FAST := $(BUILD)/sim_g1_fast/sim_g1

$(SIM_G1):      G1_FLAGS := --assert $(RAND_INIT) $(call flist,sva)
$(SIM_G1_FAST): G1_FLAGS := --x-assign fast --x-initial unique

$(SIM_G1) $(SIM_G1_FAST): $(call files,$(SIM_LISTS) sva) verification/tb/g1_sim.sv \
    $(MODELS) verification/sim/sim_g1.cpp verification/sim/uart_receiver.h verification/sim/frame_file.h $(VLT)
	@mkdir -p $(@D)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 -Wall -Wno-fatal $(VLT) \
	  $(call flist,$(SIM_LISTS)) $(G1_FLAGS) $(MODELS) \
	  verification/tb/g1_sim.sv --top-module g1_sim --Mdir $(@D) \
	  $(abspath verification/sim/sim_g1.cpp) -CFLAGS "-std=c++17" \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O1 OPT_GLOBAL=-O2" -o sim_g1 \
	  > $(@D)/build.log 2>&1 || (tail -40 $(@D)/build.log; exit 1)

# The loader on a simulated network. The flash tests use the real g1flash tool. "loader-flash-full"
# writes a whole flash at its real size, which takes several minutes.

LOADER_JOBS  ?= 3
LOADER_TESTS := loader-net loader-boot loader-zephyr-net loader-protocol loader-flash-write loader-flash-repair \
                loader-flash-full
.PHONY: $(LOADER_TESTS)
$(LOADER_TESTS): loader-%: $(BUILD)/loader/loader_sim.hex $(SIM_G1) $(SIM_G1_FAST) \
                           $(BUILD)/zephyr/hello.hex $(BUILD)/zephyr/board.hex $(BUILD)/zephyr/net.hex
	python3 verification/loader/run.py --jobs $(LOADER_JOBS) test_$(subst -,_,$*)

.PHONY: isa-ram isa-sdram
isa: isa-ram isa-sdram
isa-ram: $(SIM_SOC_RAM)
isa-ram: ISA_BASE := 0
isa-sdram: $(SIM_SOC)
isa-sdram: ISA_BASE := 0x80000000
isa-ram isa-sdram:
	python3 scripts/verification/run_isa.py --tests $(RISCV_TESTS) --sim $< --base $(ISA_BASE) \
	  --build $(BUILD)/$@ --cross $(CROSS) -j $(JOBS)

# How fast typical work runs, by where the code and the data are

.PHONY: bench
bench: $(SIM_SOC) $(SIM_SOC_RAM)
	@mkdir -p $(BUILD)/bench
	@for m in "ram 0 0 $(SIM_SOC_RAM) firmware" "sdram_code 0x80000000 0 $(SIM_SOC) sdram" \
	  "sdram 0x80000000 0x80000000 $(SIM_SOC) sdram"; do set -- $$m; \
	  $(CROSS)gcc -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany -O2 -Wall -Werror -ffreestanding -nostdlib \
	    -fno-tree-loop-distribute-patterns -Wl,--no-warn-rwx-segments,--defsym=CODE=$$2,--defsym=DATA=$$3 \
	    -T sw/bench/link.ld sw/bench/start.S sw/bench/main.c -lgcc -o $(BUILD)/bench/$$1.elf && \
	  $(CROSS)objcopy -O binary $(BUILD)/bench/$$1.elf $(BUILD)/bench/$$1.bin && \
	  python3 scripts/tools/bin2hex.py $(BUILD)/bench/$$1.bin $(BUILD)/bench/$$1 && \
	  $$4 +$$5=$(BUILD)/bench/$$1.hex +baud_clocks=16 +expect=done > $(BUILD)/bench/$$1.txt 2>&1 || exit 1; done
	@cd $(BUILD)/bench && printf "%-18s%10s%12s%10s\n" clocks ram sdram_code sdram && \
	  paste -d' ' ram.txt sdram_code.txt sdram.txt | awk 'NF == 6 {printf "%-18s%10d%12d%10d\n", $$1, $$2, $$4, $$6}'

# Zephyr. "zephyr-<name>" builds an application and runs it.

ZEPHYR_ROOT  := $(abspath sw/zephyr)
ZEPHYR_FILES := $(shell find sw/zephyr -type f) scripts/tools/bin2hex.py
zephyr_build = mkdir -p $(BUILD)/zephyr && \
  cmake --fresh -GNinja -B $(BUILD)/zephyr/$(1) -S $(2) -DBOARD=pano_g1 -DBOARD_ROOT=$(ZEPHYR_ROOT) \
    -DSOC_ROOT=$(ZEPHYR_ROOT) -DDTS_ROOT=$(ZEPHYR_ROOT) \
    '-DZEPHYR_MODULES=$(ZEPHYR_ROOT);$(PANO_DEPS)/fatfs' $(3) > $(BUILD)/zephyr/$(1).log 2>&1 && \
  ninja -j $(JOBS) -C $(BUILD)/zephyr/$(1) >> $(BUILD)/zephyr/$(1).log 2>&1 || \
  (tail -40 $(BUILD)/zephyr/$(1).log; exit 1)

# Some of Zephyr's own kernel tests
ZTESTS := common timer/timer_api context msgq/msgq_api semaphore/semaphore mutex/mutex_api queue sched/schedule_api
ZTEST_NAMES := $(subst /,.,$(ZTESTS))

$(BUILD)/zephyr/hello.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,hello,$(ZEPHYR_BASE)/samples/hello_world)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/panel.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,panel,sw/zephyr/samples/panel)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/screen.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,screen,sw/zephyr/samples/screen)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/sound.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,sound,sw/zephyr/samples/sound)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/usb.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,usb,sw/zephyr/samples/usb)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/input.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,input,sw/zephyr/samples/input)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/terminal.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,terminal,sw/zephyr/samples/terminal)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/lynx.hex: $(ZEPHYR_FILES) sw/lynx_boot/boot.s scripts/tools/asm65.py
	$(call zephyr_build,lynx,sw/zephyr/samples/lynx)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/c64.hex: $(ZEPHYR_FILES) scripts/tools/asm65.py
	$(call zephyr_build,c64,sw/zephyr/samples/c64)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/nes.hex: $(ZEPHYR_FILES) scripts/tools/asm65.py
	$(call zephyr_build,nes,sw/zephyr/samples/nes)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/sms.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,sms,sw/zephyr/samples/sms)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/zx.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,zx,sw/zephyr/samples/zx)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/games.hex: $(ZEPHYR_FILES) sw/lynx_boot/boot.s scripts/tools/asm65.py
	$(call zephyr_build,games,sw/zephyr/games)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/board.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,board,sw/zephyr/tests/board)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(BUILD)/zephyr/net.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,net,sw/zephyr/samples/net)
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

$(ZTEST_NAMES:%=$(BUILD)/zephyr/test.%.hex): $(BUILD)/zephyr/test.%.hex: $(ZEPHYR_FILES)
	$(call zephyr_build,test.$*,$(ZEPHYR_BASE)/tests/kernel/$(subst .,/,$*))
	python3 scripts/tools/bin2hex.py $(@:.hex=)/zephyr/zephyr.bin $(@:.hex=)

zephyr: zephyr-hello zephyr-panel zephyr-screen zephyr-sound zephyr-terminal zephyr-input $(USB_RUNS) $(MACHINES:%=zephyr-%) $(MACHINES:%=zephyr-games-%)

zephyr-hello: $(SIM_SOC) $(BUILD)/zephyr/hello.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/hello.hex "+expect=Hello World! pano_g1"

zephyr-panel: $(SIM_SOC) $(BUILD)/zephyr/panel.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/panel.hex +type=zephyr +expect=ZEPHYR

# The picture is left in screen.ppm.
zephyr-screen: $(SIM_SOC) $(BUILD)/zephyr/screen.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/screen.hex +expect=drawn +picture=$(BUILD)/zephyr/screen.ppm +cycles=20000000
	python3 scripts/verification/check_picture.py $(BUILD)/zephyr/screen.ppm

$(MACHINES:%=zephyr-%): zephyr-%: $(BUILD)/sim_soc_%/sim_soc $(BUILD)/zephyr/%.hex
	$< +sdram=$(BUILD)/zephyr/$*.hex +expect=shown +picture=$(BUILD)/zephyr/$*.ppm \
	  +sound=$(BUILD)/zephyr/$*.wav +cycles=20000000
	python3 scripts/verification/check_machine.py $* $(BUILD)/zephyr/$*.ppm
	python3 scripts/verification/check_sound.py $(BUILD)/zephyr/$*.wav $(if $(filter zx,$*),731 731 --within 1,440 440)

zephyr-sound: $(SIM_SOC) $(BUILD)/zephyr/sound.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/sound.hex +expect=playing +sound=$(BUILD)/zephyr/sound.wav +cycles=20000000
	python3 scripts/verification/check_sound.py $(BUILD)/zephyr/sound.wav 440 1000 --size 8000

# A user finds a machine's demo on a memory stick, plays it, looks at the menu, and plays on.
.PHONY: $(MACHINES:%=zephyr-games-%)
$(MACHINES:%=zephyr-games-%): zephyr-games-%: $(BUILD)/sim_soc_%/sim_soc $(BUILD)/zephyr/games.hex $(BUILD)/zephyr/%.hex
	python3 scripts/verification/stick_image.py games $(BUILD)/zephyr/$@.img $* \
	  $(firstword $(wildcard sw/zephyr/samples/$*/src/demo.h) $(BUILD)/zephyr/$*/demo.inc)
	$< +sdram=$(BUILD)/zephyr/games.hex +stick=$(BUILD)/zephyr/$@.img +usb_seed=$(SEED)1 \
	  +script=verification/games/$*.txt +picture=$(BUILD)/zephyr/$@.ppm +cycles=80000000 > $(BUILD)/zephyr/$@.out 2>&1 \
	  || (tail -30 $(BUILD)/zephyr/$@.out; echo "FAIL $@/script: it did not finish, or the model found an error"; exit 1)
	! grep "stick cannot be read" $(BUILD)/zephyr/$@.out || (echo "FAIL $@/stick: the program lost the memory stick"; exit 1)
	python3 scripts/verification/check_machine.py $* $(BUILD)/zephyr/$@.ppm

# A keyboard and two gamepads, which press their keys in turn
zephyr-input: $(SIM_SOC) $(BUILD)/zephyr/input.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/input.hex +usb_input "+expect=held: pads 0000 0800 keys." +usb_seed=$(SEED)2 \
	  +cycles=80000000 > $(BUILD)/zephyr/input.out 2>&1 \
	  || (tail -30 $(BUILD)/zephyr/input.out; echo "FAIL $@/sample: it did not finish, or the model found an error"; exit 1)
	python3 scripts/verification/check_input.py $(BUILD)/zephyr/input.out

# A memory stick, whose image is checked afterwards: at both speeds, and one that is pulled out while it is read.
# The model behaves differently with odd and even seeds.
USB_RUNS := zephyr-usb zephyr-usb-full zephyr-usb-unplug
.PHONY: $(USB_RUNS)
zephyr-usb:        USB_ARGS := +usb_seed=$(SEED)1
zephyr-usb-full:   USB_ARGS := +usb_seed=$(SEED)2 +stick_speed=full
zephyr-usb-unplug: USB_ARGS := +usb_seed=$(SEED)3 +unplug=8500000
$(USB_RUNS): $(SIM_SOC) $(BUILD)/zephyr/usb.hex
	python3 scripts/verification/stick_image.py make $(BUILD)/zephyr/$@.img
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/usb.hex +stick=$(BUILD)/zephyr/$@.img "+expect=memory stick done" $(USB_ARGS) \
	  +cycles=80000000 > $(BUILD)/zephyr/$@.out 2>&1 \
	  || (tail -30 $(BUILD)/zephyr/$@.out; echo "FAIL $@/sample: it did not finish, or the model found an error"; exit 1)
	$(if $(findstring unplug,$@),,!) grep -q "memory stick failed" $(BUILD)/zephyr/$@.out \
	  || (echo "FAIL $@/errors: the sample saw $(if $(findstring unplug,$@),no,an) error"; exit 1)
	python3 scripts/verification/stick_image.py check $(BUILD)/zephyr/$@.img $(BUILD)/zephyr/$@.out

zephyr-terminal: $(SIM_SOC) $(BUILD)/zephyr/terminal.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/terminal.hex +expect=drawn +picture=$(BUILD)/zephyr/terminal.ppm \
	  +cycles=20000000
	python3 scripts/verification/check_terminal.py $(BUILD)/zephyr/terminal.ppm

zephyr-tests: $(ZTEST_NAMES:%=zephyr-test-%)

.PHONY: $(ZTEST_NAMES:%=zephyr-test-%)
$(ZTEST_NAMES:%=zephyr-test-%): zephyr-test-%: $(SIM_SOC) $(BUILD)/zephyr/test.%.hex
	$(SIM_SOC) +sdram=$(BUILD)/zephyr/test.$*.hex "+expect=PROJECT EXECUTION SUCCESSFUL" \
	  +cycles=600000000

# The terminal's text and escape sequences, on this computer

SCREEN := $(BUILD)/terminal/screen

$(SCREEN): verification/terminal/screen_main.c sw/zephyr/terminal/screen.c sw/zephyr/terminal/screen.h
	@mkdir -p $(@D)
	cc -std=c11 -O1 -g -Wall -Wextra -Wconversion -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
	  -Isw/zephyr/terminal $(filter %.c,$^) -o $@

.PHONY: terminal
terminal: $(SCREEN)
	SCREEN=$(abspath $(SCREEN)) python3 verification/terminal/test_screen.py

# Every check, with the results written to docs/vplan/STATUS.md

regress:
	python3 scripts/verification/regress.py --jobs $(JOBS)

# MACHINE=lynx, c64, nes, sms or zx adds that emulated machine. See docs/spec/machines.md.
# Yosys 0.72 stops with a failed assertion when it changes the encoding of the state in lynx_core,
# the other cores, their picture units and machine_cache. Modules with parameters only exist after hierarchy.

MACHINE      ?= none
MACHINE_none := 0
MACHINE_lynx := 1
MACHINE_c64  := 2
MACHINE_nes  := 3
MACHINE_sms  := 4
MACHINE_zx   := 5
MACHINE_ID   := $(MACHINE_$(MACHINE))
ifeq ($(MACHINE_ID),)
$(error MACHINE must be none, lynx, c64, nes, sms or zx)
endif
FPGA_SUFFIX  := $(if $(filter-out none,$(MACHINE)),-$(MACHINE))
SYNTH        := $(BUILD)/synth$(FPGA_SUFFIX)

# FPGA size estimate and netlist for ISE. The loader is in the boot ROM. ISE does not know Yosys's
# $scopeinfo cells, which only record names. Splitting the ports keeps the bit numbers of usb_addr_o[17:1],
# which would otherwise be off by one in the netlist, and so on the pins. ISE also wants a value on unused inputs.

$(SYNTH)/pano_g1_top.v: $(call files,$(S3E_LISTS))
	@mkdir -p $(@D)
	$(SV2V) $(addprefix -I,$(call incs,$(S3E_LISTS))) $^ > $@

$(SYNTH)/pano_g1_top.edf: $(SYNTH)/pano_g1_top.v $(BUILD)/loader/loader.hex Makefile
	cp $(BUILD)/loader/loader.hex $(SYNTH)
	printf '%s\n' 'read_verilog pano_g1_top.v' 'chparam -set RomInitFile "loader.hex" pano_g1_top' \
	  'chparam -set Machine $(MACHINE_ID) pano_g1_top' \
	  'hierarchy -top pano_g1_top' \
	  'setattr -set fsm_encoding "none" lynx_core/w:state_q c64_core/w:state_q nes_core/w:state_q nes_ppu/w:state_q sms_core/w:state_q sms_vdp/w:state_q zx_*/w:state_q cpu_z80/w:state_q apb_usb/w:state_q *machine_cache*/w:state_q' 'synth_xilinx -family xc3se -ise -flatten -nowidelut -top pano_g1_top' \
	  'delete t:$$scopeinfo' 'splitnets -ports -format []' 'opt_clean -purge' 'setundef -zero' 'tee -o stat.txt stat' 'write_edif -pvector bra pano_g1_top.edf' 'write_json pano_g1_top.json' > $(SYNTH)/synth.ys
	cd $(SYNTH) && $(YOSYS) -q synth.ys

.PHONY: $(MACHINES:%=synth-%)
$(MACHINES:%=synth-%): synth-%:
	$(MAKE) synth MACHINE=$*

synth: $(SYNTH)/pano_g1_top.edf
	python3 scripts/verification/check_synth.py $(SYNTH)/stat.txt $(SYNTH)/pano_g1_top.json

# Place, route, check the pins and timing, and write a bitstream. Needs Xilinx ISE; see docs/spec/tools.md.

ise: $(SYNTH)/pano_g1_top.edf
	scripts/tools/ise/build.sh $(SYNTH) $(BUILD)/ise$(FPGA_SUFFIX)

# Starts the placed and routed design in simulation. Needs "make ise" first.
netlist:
	python3 verification/netlist/run.py $(BUILD)/ise$(FPGA_SUFFIX) $(BUILD)/netlist$(FPGA_SUFFIX)

clean:
	rm -rf $(BUILD)
