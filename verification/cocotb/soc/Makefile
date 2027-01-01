# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = soc
COCOTB_TOPLEVEL = pano_soc_sim
FILELISTS       = hazard3 pano_soc prim_generic sva
EXTRA_SOURCES   = $(addprefix $(ROOT)/verification/,models/sdram_model.sv models/codec_model.sv tb/pano_soc_sim.sv) \
                  $(addprefix $(ROOT)/rtl/periph/,vga_ctrl.sv periph_rst_seq.sv usb_host_if.sv)

include ../common/cocotb.mk

ifndef FIRMWARE
$(error set FIRMWARE to the panel sample's .hex file)
endif
SIM_ARGS += +sdram=$(abspath $(FIRMWARE))
