# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = disp
COCOTB_TOPLEVEL = disp_tb
FILELISTS       = hazard3 pano_soc prim_generic sva
EXTRA_SOURCES   = $(addprefix $(ROOT)/verification/,models/sdram_model.sv tb/disp_tb.sv) \
                  $(ROOT)/rtl/periph/vga_ctrl.sv

include ../common/cocotb.mk

# Pictures go to and from the testbench in files.
SIM_ARGS += +dir=$(SIM_BUILD)
