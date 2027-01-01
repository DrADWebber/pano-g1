/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
#pragma once

#include "soc.h"

/* What the flash holds. The bitstream is at address 0. */
#define FLASH_IMAGE    0xC0000u    /* Zephyr: a header page, then the image */
#define FLASH_IDENTITY 0xF0000u    /* this unit's Ethernet address */

void flash_init(void);
void flash_stop(void);
bool flash_busy(void);
void flash_read(uint32_t addr, uint8_t *p, size_t n);
void flash_erase_start(uint32_t addr);
void flash_program(uint32_t addr, const uint8_t *p, size_t n);
void flash_unprotect(void);
