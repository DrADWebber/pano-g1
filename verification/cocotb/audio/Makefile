# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = audio
COCOTB_TOPLEVEL = audio_tb
FILELISTS       = hazard3 pano_soc prim_generic sva
EXTRA_SOURCES   = $(addprefix $(ROOT)/verification/,models/codec_model.sv tb/audio_tb.sv)

include ../common/cocotb.mk
