# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = usb
COCOTB_TOPLEVEL = usb_tb
FILELISTS       = hazard3 pano_soc prim_generic sva
EXTRA_SOURCES   = $(ROOT)/verification/tb/usb_tb.sv $(addprefix $(ROOT)/rtl/periph/,periph_rst_seq.sv usb_host_if.sv)

include ../common/cocotb.mk
