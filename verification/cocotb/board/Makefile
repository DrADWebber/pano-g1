# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

BLOCK           = board
COCOTB_TOPLEVEL = g1_board
FILELISTS       = hazard3 pano_soc prim_generic pano_g1_top sva
EXTRA_SOURCES   = $(addprefix $(ROOT)/verification/,models/spi_flash.sv models/lpddr_pins.sv models/phy_mdio.sv tb/g1_board.sv)

COMPILE_ARGS += -CFLAGS -fcoroutines

include ../common/cocotb.mk
export PYTHONPATH := $(ROOT)/verification/loader:$(PYTHONPATH)

ifndef ROM
$(error set ROM to loader_sim.hex, and FLASH to an image of the flash)
endif
SIM_ARGS += +rom=$(abspath $(ROM)) +flash=$(abspath $(FLASH))
