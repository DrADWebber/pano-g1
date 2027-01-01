# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

cmake_minimum_required(VERSION 3.20.0)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(nes)

set(asm65 ${CMAKE_CURRENT_LIST_DIR}/../../../../scripts/tools/asm65.py)
set(demo ${CMAKE_CURRENT_LIST_DIR}/demo.s)
set(demo_inc ${CMAKE_CURRENT_BINARY_DIR}/demo.inc)
add_custom_command(OUTPUT ${demo_inc} DEPENDS ${demo} ${asm65}
  COMMAND ${PYTHON_EXECUTABLE} ${asm65} ${demo} ${demo_inc} --base 0xBFF0 --size 0x4010)

target_include_directories(app PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
target_sources(app PRIVATE src/main.c ${demo_inc})
