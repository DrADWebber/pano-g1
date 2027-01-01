# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
#
# Shared cocotb settings. A block's Makefile sets BLOCK, COCOTB_TOPLEVEL and FILELISTS, then
# includes this file.
#
#   make              run the block's tests
#   make TEST=name    run tests whose names match
#   make WAVES=1      also write an FST waveform
#   make COV=1   also collect line, toggle and cover-property coverage
#   make SEED=n       set the random seed

ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../../..)

SIM             = verilator
TOPLEVEL_LANG   = verilog
COCOTB_TEST_MODULES ?= test_$(BLOCK)
BUILD          ?= $(ROOT)/build
SIM_BUILD      ?= $(abspath $(BUILD))/cocotb/$(BLOCK)$(if $(filter 1,$(COV)),_cov)
COCOTB_RESULTS_FILE ?= $(SIM_BUILD)/results.xml
export COCOTB_RESULTS_FILE
export PYTHONPATH := $(ROOT)/verification/cocotb:$(ROOT)/verification:$(CURDIR):$(PYTHONPATH)

# Filelists hold paths relative to the project root, so expand them here. This also makes every
# source a build dependency.
FILE_ENTRIES := $(foreach f,$(FILELISTS),$(shell grep -v '^//' $(ROOT)/filelist/$(f).f))
VERILOG_SOURCES += $(addprefix $(ROOT)/,$(filter-out +%,$(FILE_ENTRIES)))
VERILOG_SOURCES += $(EXTRA_SOURCES)
COMPILE_ARGS += $(patsubst +incdir+%,+incdir+$(ROOT)/%,$(filter +incdir+%,$(FILE_ENTRIES)))

COMPILE_ARGS += $(ROOT)/verification/lint/pano_g1.vlt
CUSTOM_COMPILE_DEPS += $(ROOT)/verification/lint/pano_g1.vlt $(ROOT)/verification/cocotb/common/coverage.vlt $(ROOT)/verification/cocotb/common/cocotb.mk
COMPILE_ARGS += -Wall -Wno-fatal -Wno-UNUSEDSIGNAL --assert --timing
COMPILE_ARGS += --x-assign unique --x-initial unique

ifdef TEST
export COCOTB_TEST_FILTER = $(TEST)
endif
# One seed sets both the test's random choices and the values of the registers before reset. Without
# SEED, each run picks a new one and prints it.
ifndef SEED
SEED := $(shell shuf -i 1-2000000000 -n 1)
endif
$(info SEED=$(SEED))
export COCOTB_RANDOM_SEED = $(SEED)
# For coverage, registers start with zeros. Otherwise, a random value that a reset changes would count as a toggle.
SIM_ARGS += +verilator+seed+$(SEED) +verilator+rand+reset+$(if $(filter 1,$(COV)),0,2)

ifeq ($(WAVES),1)
COMPILE_ARGS += --trace-fst --trace-structs
SIM_ARGS     += --trace
endif

ifeq ($(COV),1)
# The default leaves out signals of more than 256 bits, such as the requests of all users of the SDRAM.
COMPILE_ARGS += --coverage --coverage-max-width 4096 $(ROOT)/verification/cocotb/common/coverage.vlt
COV_FILE     ?= $(SIM_BUILD)/coverage.dat
SIM_ARGS     += +verilator+coverage+file+$(COV_FILE)
endif

# cocotb's default target does nothing if the results file is newer than the simulator, even when a test
# has changed. "sim" always runs the tests.
.DEFAULT_GOAL := sim

# With "make -j", cocotb could look at the old results before they are deleted, run nothing, and report success.
.NOTPARALLEL:

include $(shell cocotb-config --makefiles)/Makefile.sim
