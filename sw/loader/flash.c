/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * M25P80 SPI flash.
 *
 * A read leaves the chip selected, so that reading the next address only has to carry on.
 */

#include "flash.h"

enum {
	CMD_WRITE_STATUS = 0x01,
	CMD_PROGRAM      = 0x02,
	CMD_READ         = 0x03,
	CMD_READ_STATUS  = 0x05,
	CMD_WRITE_ENABLE = 0x06,
	CMD_WAKE         = 0xAB,
	CMD_ERASE_SECTOR = 0xD8,
};

#define STATUS_BUSY    0x01
#define STATUS_PROTECT 0x1C

static bool changing;           /* an erase or program may be running */
static bool reading;            /* the chip is selected, and sends next_read next */
static uint32_t next_read;

static uint8_t transfer(uint8_t out)
{
	SPI_SPDR = out;
	while (SPI_SPSR & 1) {
	}
	return (uint8_t)SPI_SPDR;
}

static void end(void)
{
	SPI_SPSS = 0;
	reading = false;
}

static void begin(uint8_t cmd)
{
	if (reading) {
		end();
	}
	SPI_SPSS = 1;
	transfer(cmd);
}

static void begin_at(uint8_t cmd, uint32_t addr)
{
	begin(cmd);
	transfer((uint8_t)(addr >> 16));
	transfer((uint8_t)(addr >> 8));
	transfer((uint8_t)addr);
}

static uint8_t read_status(void)
{
	uint8_t status;

	begin(CMD_READ_STATUS);
	status = transfer(0);
	end();
	return status;
}

static void write_enable(void)
{
	begin(CMD_WRITE_ENABLE);
	end();
}

bool flash_busy(void)
{
	if (changing) {
		changing = read_status() & STATUS_BUSY;
	}
	return changing;
}

/* An erase takes up to 3 seconds. The limit is for a missing or broken chip. */
static void wait_ready(void)
{
	uint64_t limit = after_ms(5000);

	while (flash_busy() && now() < limit) {
	}
}

void flash_init(void)
{
	SPI_SPER = 0;
	SPI_SPCR = 0x40;        /* mode 0, 12.5 MHz */
	begin(CMD_WAKE);
	end();
	for (uint64_t limit = after_ms(1); now() < limit;) {
	}
	changing = true;
	wait_ready();           /* an erase may have been running at the last reset */
}

void flash_read(uint32_t addr, uint8_t *p, size_t n)
{
	wait_ready();
	if (!reading || addr != next_read) {
		begin_at(CMD_READ, addr);
		reading = true;
	}
	next_read = addr + n;
	for (; n >= 4; n -= 4) {        /* the controller queues 4 bytes */
		SPI_SPDR = 0;
		SPI_SPDR = 0;
		SPI_SPDR = 0;
		SPI_SPDR = 0;
		for (int i = 0; i < 4; i++) {
			while (SPI_SPSR & 1) {
			}
			*p++ = (uint8_t)SPI_SPDR;
		}
	}
	while (n--) {
		*p++ = transfer(0);
	}
}

/* Returns while the erase is still running. */
void flash_erase_start(uint32_t addr)
{
	wait_ready();
	write_enable();
	begin_at(CMD_ERASE_SECTOR, addr);
	end();
	changing = true;
}

/* The bytes must all be in one 256-byte page. */
void flash_program(uint32_t addr, const uint8_t *p, size_t n)
{
	wait_ready();
	write_enable();
	begin_at(CMD_PROGRAM, addr);
	while (n--) {
		transfer(*p++);
	}
	end();
	changing = true;
	wait_ready();
}

void flash_unprotect(void)
{
	wait_ready();
	if (read_status() & STATUS_PROTECT) {
		write_enable();
		begin(CMD_WRITE_STATUS);
		transfer(0);
		end();
		changing = true;
		wait_ready();
	}
}

/* Leaves the controller as it was at reset. */
void flash_stop(void)
{
	end();
	SPI_SPCR = 0;
}
