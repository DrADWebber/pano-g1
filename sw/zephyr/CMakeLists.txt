# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

zephyr_include_directories(include)

if(CONFIG_UHC_ISP1760)
  zephyr_library_named(pano_usb)
  zephyr_library_include_directories(${ZEPHYR_BASE}/drivers/i2c ${ZEPHYR_BASE}/drivers/usb/uhc
    ${ZEPHYR_BASE}/subsys/usb/host)
  zephyr_library_sources(drivers/uhc_isp1760.c)
  zephyr_library_sources_ifdef(CONFIG_USBH_STORAGE_PANO drivers/usb_storage.c)
  zephyr_library_sources_ifdef(CONFIG_USBH_INPUT_PANO drivers/usb_input.c drivers/hid_pad.c)
endif()

if(CONFIG_MDIO_PANO_G1 OR CONFIG_ETH_PANO_G1 OR CONFIG_DISPLAY_PANO_G1 OR CONFIG_DMA_PANO_G1 OR
   CONFIG_MACHINE_PANO_G1 OR CONFIG_AUDIO_PANO_G1)
  zephyr_library()
  if(CONFIG_AUDIO_PANO_G1)
    zephyr_library_include_directories(${ZEPHYR_BASE}/drivers/i2c)
    zephyr_library_sources(drivers/audio_pano_g1.c)
  endif()
  zephyr_library_sources_ifdef(CONFIG_DISPLAY_PANO_G1 drivers/display_pano_g1.c)
  zephyr_library_sources_ifdef(CONFIG_DMA_PANO_G1 drivers/dma_pano_g1.c)
  if(CONFIG_MACHINE_PANO_G1)
    set(asm65 ${CMAKE_CURRENT_LIST_DIR}/../../scripts/tools/asm65.py)
    set(boot ${CMAKE_CURRENT_LIST_DIR}/../lynx_boot/boot.s)
    set(boot_inc ${CMAKE_CURRENT_BINARY_DIR}/lynx_boot.inc)
    add_custom_command(OUTPUT ${boot_inc} DEPENDS ${boot} ${asm65}
      COMMAND ${PYTHON_EXECUTABLE} ${asm65} ${boot} ${boot_inc} --base 0xFE00 --size 512)
    zephyr_library_include_directories(${CMAKE_CURRENT_BINARY_DIR})
    zephyr_library_sources(drivers/machine_pano_g1.c drivers/zx_files.c drivers/archive.c ${boot_inc})
  endif()
  zephyr_library_sources_ifdef(CONFIG_MDIO_PANO_G1 drivers/mdio_pano_g1.c)
  zephyr_library_sources_ifdef(CONFIG_ETH_PANO_G1 drivers/eth_pano_g1.c)
  zephyr_library_sources_ifdef(CONFIG_PANO_TERMINAL terminal/terminal.c terminal/screen.c)
endif()
