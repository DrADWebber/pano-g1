# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = sdram
COCOTB_TOPLEVEL = sdram_tb
FILELISTS       = hazard3 pano_soc prim_generic sva
EXTRA_SOURCES   = $(addprefix $(ROOT)/verification/,models/sdram_model.sv tb/sdram_tb.sv)

include ../common/cocotb.mk
