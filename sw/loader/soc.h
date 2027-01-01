/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Hardware registers, time and small helpers. The address map is in rtl/soc/pano_soc_pkg.sv.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define REG(addr) (*(volatile uint32_t *)(addr))

#define UART_THR   REG(0x40000000)
#define UART_DLM   REG(0x40000004)
#define UART_FCR   REG(0x40000008)
#define UART_LCR   REG(0x4000000C)
#define UART_LSR   REG(0x40000014)
#define UART_DLF   REG(0x400000C0)

#define MTIME_LO   REG(0x40001000)
#define MTIME_HI   REG(0x40001004)

#define GPIO_OUT   REG(0x40002000)
#define GPIO_IN    REG(0x40002008)
#define LED_RED    1u
#define LED_GREEN  2u
#define LED_BLUE   4u
#define BUTTON     1u

#define SPI_SPCR   REG(0x40003000)
#define SPI_SPSR   REG(0x40003004)
#define SPI_SPDR   REG(0x40003008)
#define SPI_SPER   REG(0x4000300C)
#define SPI_SPSS   REG(0x40003010)

#define WDT_CSR0   REG(0x40004000)
#define WDT_WIDTH  REG(0x4000400C)
#define WDT_WRS    8u
#define WDT_WDS    4u
#define WDT_ENABLE 2u

#define ETH_CTRL   REG(0x40005000)
#define ETH_STATUS REG(0x40005004)
#define ETH_RXLEN  REG(0x40005008)
#define ETH_RXFREE REG(0x4000500C)
#define ETH_TXLEN  REG(0x40005010)
#define ETH_MACLO  REG(0x40005014)
#define ETH_MACHI  REG(0x40005018)
#define ETH_MDIO   REG(0x4000501C)
#define ETH_RXBUF  0x40006000u
#define ETH_TXBUF  0x40007000u
#define ETH_READY    2u
#define ETH_RX_VALID 4u
#define ETH_TX_BUSY  8u
#define ETH_RX_INDEX 16u

/* Simulation divides these to make time pass faster. */
#ifndef TICKS_PER_MS
#define TICKS_PER_MS 25000u
#endif
#ifndef WDT_BITS
#define WDT_BITS 28u    /* 2^29 clocks, or 21 seconds */
#endif

static inline uint64_t now(void)
{
	uint32_t hi, lo;

	do {
		hi = MTIME_HI;
		lo = MTIME_LO;
	} while (hi != MTIME_HI);
	return (uint64_t)hi << 32 | lo;
}

/* The time "ms" from now, for ms up to 170 seconds. */
static inline uint64_t after_ms(uint32_t ms)
{
	return now() + ms * TICKS_PER_MS;
}

static inline uint16_t get16(const uint8_t *p)
{
	return (uint16_t)(p[0] << 8 | p[1]);
}

static inline uint32_t get32(const uint8_t *p)
{
	return (uint32_t)get16(p) << 16 | get16(p + 2);
}

static inline void put16(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)(v >> 8);
	p[1] = (uint8_t)v;
}

static inline void put32(uint8_t *p, uint32_t v)
{
	put16(p, v >> 16);
	put16(p + 2, v);
}

/* main.c */
void *memcpy(void *dst, const void *src, size_t n);
void *memset(void *dst, int c, size_t n);
int memcmp(const void *a, const void *b, size_t n);
uint32_t crc32(uint32_t crc, const uint8_t *p, size_t n);
void feed_watchdog(void);
void print(const char *s);
void print_hex(uint32_t v, int digits);
void print_ip(uint32_t ip);
void stay_in_loader(void);
void flash_is_changing(void);    /* also stays, even after a watchdog reset */
_Noreturn void restart(void);
