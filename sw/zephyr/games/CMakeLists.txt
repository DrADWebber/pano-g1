# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0

cmake_minimum_required(VERSION 3.20.0)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(games)

target_include_directories(app PRIVATE ../drivers)
target_sources(app PRIVATE src/main.c src/game.c src/files.c src/keymap.c)
