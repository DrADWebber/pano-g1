/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Driver for the emulated machine (rtl/machine/apb_machine.sv).
 */

#define DT_DRV_COMPAT pano_g1_machine

#include <errno.h>
#include <string.h>
#include <pano/machine.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/sys_io.h>
#include <zephyr/sys/util.h>

#include "zx_files.h"

#define CTRL    0x00
#define MEMORY  0x04
#define PICTURE 0x08
#define INPUT   0x0C
#define CART    0x10
#define STATUS  0x14
#define KEYS0   0x20
#define KEYS1   0x24

#define CTRL_RUN       BIT(0)
#define CTRL_HOLD      BIT(1)
#define STATUS_STOPPED BIT(0)
#define KIND_LYNX      1
#define KIND_C64       2
#define KIND_NES       3
#define KIND_SMS       4
#define KIND_ZX        5

/* The Lynx's memory */
#define LYNX_RAM_SIZE  0x10000
#define LYNX_ROM       0x1FE00
#define LYNX_PROGRAM   0x1FFF4
#define LYNX_BANK(n)   (0x100000 + (n) * LYNX_BANK_SIZE)
#define LYNX_BANK_SIZE 0x80000
#define LYNX_PAGES     256

#define LNX_HEADER 64
#define BLL_HEADER 10

/* The C64's memory */
#define C64_RAM_SIZE   0x10000
#define C64_BASIC      0x1A000
#define C64_CHARACTERS 0x1D000
#define C64_KERNAL     0x1E000
#define C64_COLOURS    0x2D800
#define C64_CART_RAM   0x2DF00
#define C64_CART_LOW   0x100000
#define C64_CART_HIGH  0x180000
#define C64_CART_SIZE  0x100000
#define C64_BANK       0x2000

#define CRT_HEADER      0x40
#define T64_HEADER      0x40
#define T64_ENTRY       0x20
#define CRT_CHIP_HEADER 0x10
#define CRT_BANKS       128

/* The NES's memory */
#define NES_RAM_SIZE    0x8000          /* all its RAMs */
#define NES_PROGRAM     0x100000
#define NES_PATTERNS    0x180000
#define NES_LARGEST     0x80000         /* of each */

#define INES_HEADER     16
#define INES_TRAINER    512
#define INES_VERTICAL   BIT(0)
#define INES_TRAINED    BIT(2)
#define INES_FOUR       BIT(3)

/* The Master System's memory */
#define SMS_RAM_SIZE   0x10000          /* all its RAMs */
#define SMS_CART       0x100000
#define SMS_LARGEST    0x100000
#define SMS_BANK       0x4000
#define SMS_PLAIN      0xC000           /* what a cartridge can have without banks */
#define SMS_HEADER     512              /* of some old tools */
#define SMS_CHECKSUM   0x7FE6

/* CART of the Spectrum */
#define ZX_BIG         BIT(0)
#define ZX_SNAPSHOT    BIT(1)

/* The three picture buffers: RGB444, 1024 bytes a line. The NES uses the middle 256 pixels of the 320. */
#define PICTURE_BUFFER  0x40000
#define PICTURE_LINE    1024
#define PICTURE_LINES   240
#define NES_SIDE        (32 * 2)
#define NES_RIGHT_SIDE  (288 * 2)

struct machine_pano_config {
	mem_addr_t regs;
	uint8_t *memory;
	uint32_t pictures;
};

/* Our own boot ROM, sw/lynx_boot */
static const uint8_t lynx_boot[512] = {
#include "lynx_boot.inc"
};

static bool is_kind(const struct device *dev, uint32_t kind)
{
	const struct machine_pano_config *config = dev->config;

	return (sys_read32(config->regs + STATUS) >> 8 & 0xFF) == kind;
}

enum pano_machine pano_machine_kind(const struct device *dev)
{
	const struct machine_pano_config *config = dev->config;
	uint32_t kind = sys_read32(config->regs + STATUS) >> 8 & 0xFF;

	return kind <= KIND_ZX ? (enum pano_machine)kind : PANO_MACHINE_NONE;
}

static int stop(const struct device *dev, uint32_t ctrl)
{
	const struct machine_pano_config *config = dev->config;

	sys_write32(ctrl, config->regs + CTRL);
	/* It finishes a cycle of its CPU, at most with a long list of sprites, and empties its cache. */
	for (int i = 0; !(sys_read32(config->regs + STATUS) & STATUS_STOPPED); i++) {
		if (i > 1000) {
			return -EIO;
		}
		k_msleep(1);
	}
	return 0;
}

/* The address bits of a page, 0 for no bank, or -EINVAL */
static int page_bits(size_t page)
{
	switch (page) {
	case 0:
		return 0;
	case 256:
		return 8;
	case 512:
		return 9;
	case 1024:
		return 10;
	case 2048:
		return 11;
	default:
		return -EINVAL;
	}
}

static int load_program(uint8_t *memory, const uint8_t *image, size_t size)
{
	uint16_t address = sys_get_be16(image + 2);
	size_t length = sys_get_be16(image + 4);

	/* The length counts the header. Some tools get it wrong. */
	if (length <= BLL_HEADER || length > size) {
		length = size;
	}
	length -= BLL_HEADER;
	if (address < 0x100 || address + length > LYNX_RAM_SIZE) {
		return -EINVAL;
	}
	memcpy(memory + address, image + BLL_HEADER, length);
	sys_put_le16(address, memory + LYNX_PROGRAM);
	return 0;
}

int pano_lynx_load(const struct device *dev, const uint8_t *image, size_t size)
{
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	bool program = size > BLL_HEADER && image[0] == 0x80 && image[1] == 0x08 &&
		       memcmp(image + 6, "BS93", 4) == 0;
	size_t page[2] = {0, 0};
	int bits[2], ret;

	if (!is_kind(dev, KIND_LYNX)) {
		return -ENODEV;
	}
	if (!program) {
		if (size > LNX_HEADER && memcmp(image, "LYNX", 4) == 0) {
			page[0] = sys_get_le16(image + 4);
			page[1] = sys_get_le16(image + 6);
			image += LNX_HEADER;
			size -= LNX_HEADER;
		} else if (size % LYNX_PAGES == 0) {
			page[0] = size / LYNX_PAGES;
		}
		if (page[0] == 0) {
			return -EINVAL;
		}
	}
	for (int i = 0; i < 2; i++) {
		bits[i] = page_bits(page[i]);
		if (bits[i] < 0) {
			return bits[i];
		}
	}

	ret = stop(dev, 0);
	if (ret != 0) {
		return ret;
	}
	memset(memory, 0, LYNX_RAM_SIZE);
	memcpy(memory + LYNX_ROM, lynx_boot, sizeof(lynx_boot));
	if (program) {
		ret = load_program(memory, image, size);
		if (ret != 0) {
			return ret;
		}
	}
	for (int i = 0; i < 2; i++) {
		size_t length = program ? 0 : MIN(page[i] * LYNX_PAGES, size);

		if (page[i] != 0) {
			memcpy(memory + LYNX_BANK(i), image, length);
			/* What the cartridge does not have */
			memset(memory + LYNX_BANK(i) + length, 0xFF, page[i] * LYNX_PAGES - length);
		}
		image += length;
		size -= length;
	}
	sys_write32(bits[1] << 4 | bits[0], config->regs + CART);
	sys_write32(0, config->regs + INPUT);
	return 0;
}

/* One chip of a cartridge, into both places where the hardware may look for it */
static int load_chip(uint8_t *memory, int kind, uint32_t bank, uint32_t address, const uint8_t *data, size_t size)
{
	uint8_t *low = memory + C64_CART_LOW + bank * C64_BANK;
	uint8_t *high = memory + C64_CART_HIGH + bank * C64_BANK;
	bool at_low = address == 0x8000;

	/* Only a Magic Desk has more than 64 banks, and its ROM never appears in the higher place. */
	if (bank >= CRT_BANKS || (bank >= CRT_BANKS / 2 && (kind != 4 || !at_low || size != C64_BANK))) {
		return -EINVAL;
	}
	if (!at_low && address != 0xA000 && address != 0xE000 && address != 0xF000) {
		return -EINVAL;
	}
	if (size == 2 * C64_BANK && at_low) {
		memcpy(low, data, C64_BANK);
		memcpy(high, data + C64_BANK, C64_BANK);
	} else if (size == C64_BANK) {
		memcpy(at_low ? low : high, data, C64_BANK);
		if (kind == 2 && at_low) {
			memcpy(high, data, C64_BANK);   /* an Ocean cartridge shows it at both */
		}
	} else if (size == C64_BANK / 2) {
		memcpy(at_low ? low : high, data, size);
		memcpy((at_low ? low : high) + size, data, size);
	} else {
		return -EINVAL;
	}
	return 0;
}

/* The setting for CART, or -EINVAL */
static int load_crt(uint8_t *memory, const uint8_t *cart, size_t size)
{
	size_t at;
	uint32_t banks = 1;
	int kind;

	if (size < CRT_HEADER || memcmp(cart, "C64 CARTRIDGE", 13) != 0) {
		return -EINVAL;
	}
	switch (sys_get_be16(cart + 0x16)) {
	case 0:
		kind = 1;
		break;
	case 5:
		kind = 2;
		break;
	case 7:
		kind = 3;
		break;
	case 19:
		kind = 4;
		break;
	case 32:
		kind = 5;
		break;
	default:
		return -EINVAL;
	}
	memset(memory + C64_CART_LOW, 0xFF, C64_CART_SIZE);
	at = sys_get_be32(cart + 0x10);
	if (at < CRT_HEADER || at >= size) {
		return -EINVAL;
	}
	while (at < size) {
		const uint8_t *chip = cart + at;
		size_t length;
		uint32_t bank;
		int ret;

		if (size - at < CRT_CHIP_HEADER || memcmp(chip, "CHIP", 4) != 0) {
			return -EINVAL;
		}
		bank = sys_get_be16(chip + 0x0A);
		length = sys_get_be16(chip + 0x0E);
		if (length > size - at - CRT_CHIP_HEADER) {
			return -EINVAL;
		}
		ret = load_chip(memory, kind, bank, sys_get_be16(chip + 0x0C), chip + CRT_CHIP_HEADER, length);
		if (ret != 0) {
			return ret;
		}
		while (banks <= bank) {
			banks *= 2;
		}
		at += CRT_CHIP_HEADER + length;
	}
	/* The header has 0 for a line that the cartridge pulls. */
	return (int)((banks - 1) << 8 | (cart[0x19] == 0) << 4 | (cart[0x18] == 0) << 3 | (uint32_t)kind);
}

int pano_c64_load(const struct device *dev, const struct pano_c64_roms *roms, const uint8_t *cart, size_t size)
{
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	int setting = 0, ret;

	if (!is_kind(dev, KIND_C64)) {
		return -ENODEV;
	}
	if (roms == NULL && cart == NULL) {
		return -EINVAL;
	}
	ret = stop(dev, 0);
	if (ret != 0) {
		return ret;
	}
	memset(memory, 0, C64_RAM_SIZE);
	memset(memory + C64_COLOURS, 0, 0x400);
	memset(memory + C64_CART_RAM, 0, 0x100);
	if (roms != NULL) {
		memcpy(memory + C64_BASIC, roms->basic, 0x2000);
		memcpy(memory + C64_KERNAL, roms->kernal, 0x2000);
		memcpy(memory + C64_CHARACTERS, roms->characters, 0x1000);
	}
	if (cart != NULL) {
		setting = load_crt(memory, cart, size);
		if (setting < 0) {
			return setting;
		}
	}
	sys_write32((uint32_t)setting, config->regs + CART);
	sys_write32(0, config->regs + INPUT);
	pano_c64_set_keys(dev, 0);
	return 0;
}

/* A .t64 file has a header of 64 bytes, and a list with 32 for each program. */
static int find_in_t64(const uint8_t **data, size_t *size, size_t *address)
{
	const uint8_t *file = *data;
	size_t count, offset, length;

	if (*size < T64_HEADER) {
		return -EINVAL;
	}
	count = MAX(sys_get_le16(file + 0x22), 1);
	for (size_t at = T64_HEADER; count > 0 && at + T64_ENTRY <= *size; at += T64_ENTRY, count--) {
		if (file[at] == 0) {
			continue;
		}
		*address = sys_get_le16(file + at + 2);
		length = (sys_get_le16(file + at + 4) - *address) & 0xFFFF;
		offset = sys_get_le32(file + at + 8);
		if (offset >= *size) {
			return -EINVAL;
		}
		/* A common tool wrote wrong lengths. */
		*data = file + offset;
		*size = MIN(length, *size - offset);
		return 0;
	}
	return -EINVAL;
}

int pano_c64_run_program(const struct device *dev, const uint8_t *prg, size_t size)
{
	/* Where BASIC keeps the end of a program, and the KERNAL the end of what it has loaded */
	static const uint8_t ends[] = {0x2D, 0x2F, 0x31, 0xAE};
	static const uint8_t command[] = {'R', 'U', 'N', '\r'};
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	size_t address;
	int ret;

	if (size < 3) {
		return -EINVAL;
	}
	address = sys_get_le16(prg);
	if (memcmp(prg, "C64", 3) == 0) {
		ret = find_in_t64(&prg, &size, &address);
		if (ret != 0) {
			return ret;
		}
	} else {
		prg += 2;
		size -= 2;
	}
	if (address + size > C64_RAM_SIZE) {
		return -EINVAL;
	}
	ret = pano_machine_pause(dev);
	if (ret != 0) {
		return ret;
	}
	memcpy(memory + address, prg, size);
	for (int i = 0; i < ARRAY_SIZE(ends); i++) {
		sys_put_le16((uint16_t)(address + size), memory + ends[i]);
	}
	memcpy(memory + 0x277, command, sizeof(command));
	memory[0xC6] = sizeof(command);
	pano_machine_run(dev);
	return 0;
}

void pano_c64_set_keys(const struct device *dev, uint64_t keys)
{
	const struct machine_pano_config *config = dev->config;

	sys_write32((uint32_t)keys, config->regs + KEYS0);
	sys_write32((uint32_t)(keys >> 32), config->regs + KEYS1);
}

int pano_nes_load(const struct device *dev, const uint8_t *cart, size_t size)
{
	/* The iNES numbers of the boards, in the hardware's order. 34 is two boards. */
	static const uint8_t boards[] = {0, 1, 2, 3, 4, 7, 9, 10, 11, 34, 0xFF, 66, 71, 69};
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	uint32_t setting, tables;
	size_t program, patterns;
	uint8_t number;
	bool trained;
	int board, ret;

	if (!is_kind(dev, KIND_NES)) {
		return -ENODEV;
	}
	if (size < INES_HEADER || memcmp(cart, "NES\x1A", 4) != 0) {
		return -EINVAL;
	}
	program = cart[4] * 0x4000;
	patterns = cart[5] * 0x2000;
	number = cart[6] >> 4;
	/* Old tools left a text at the end of the header, and byte 7 is a part of it. */
	if ((cart[7] & 0x0C) == 0x08 || sys_get_le32(cart + 12) == 0) {
		number |= cart[7] & 0xF0;
	}
	tables = (cart[6] & INES_FOUR) ? 2 : (cart[6] & INES_VERTICAL) ? 1 : 0;
	size -= INES_HEADER;
	trained = cart[6] & INES_TRAINED;
	if (trained) {
		if (size < INES_TRAINER) {
			return -EINVAL;
		}
		size -= INES_TRAINER;
	}
	/* The hardware needs powers of two. */
	if (!IS_POWER_OF_TWO(program) || program > NES_LARGEST || patterns > NES_LARGEST ||
	    (patterns != 0 && !IS_POWER_OF_TWO(patterns)) || size < program + patterns) {
		return -EINVAL;
	}
	for (board = 0; board < ARRAY_SIZE(boards) && boards[board] != number; board++) {
	}
	if (board == ARRAY_SIZE(boards) || number == 0xFF) {
		return -ENOTSUP;
	}
	if (number == 34 && patterns != 0) {
		board++;
	}

	ret = stop(dev, 0);
	if (ret != 0) {
		return ret;
	}
	memset(memory, 0, NES_RAM_SIZE);
	cart += INES_HEADER;
	if (trained) {
		memcpy(memory + 0x7000, cart, INES_TRAINER);
		cart += INES_TRAINER;
	}
	memcpy(memory + NES_PROGRAM, cart, program);
	memcpy(memory + NES_PATTERNS, cart + program, patterns);
	for (int i = 0; i < 3 * PICTURE_LINES; i++) {
		uint8_t *line = (uint8_t *)config->pictures + i / PICTURE_LINES * PICTURE_BUFFER +
				i % PICTURE_LINES * PICTURE_LINE;

		memset(line, 0, NES_SIDE);
		memset(line + NES_RIGHT_SIDE, 0, NES_SIDE);
	}
	/* Without pattern ROM, there are 8 KB of RAM. */
	setting = (uint32_t)board | tables << 4 | LOG2(program / 0x2000) << 7;
	setting |= patterns == 0 ? BIT(6) | 3 << 10 : LOG2(patterns / 0x400) << 10;
	sys_write32(setting, config->regs + CART);
	sys_write32(0, config->regs + INPUT);
	return 0;
}

int pano_sms_load(const struct device *dev, enum pano_sms_model model, const uint8_t *cart, size_t size)
{
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	uint32_t setting = model;
	size_t space;
	int ret;

	if (!is_kind(dev, KIND_SMS)) {
		return -ENODEV;
	}
	if (size % SMS_BANK == SMS_HEADER) {
		cart += SMS_HEADER;
		size -= SMS_HEADER;
	}
	if (size == 0 || size > SMS_LARGEST) {
		return -EINVAL;
	}
	if (model == PANO_SMS_SG1000 && size <= SMS_PLAIN) {
		/* No banks. A small cartridge has some RAM. */
		setting |= 2 << 2 | (size <= 0x8000 ? BIT(4) : 0);
	} else if (size > 0x8000) {
		uint32_t sum = sys_get_le16(cart + SMS_CHECKSUM);

		/* Cartridges from Codemasters have a sum and its complement. */
		if (sum != 0 && sum + sys_get_le16(cart + SMS_CHECKSUM + 2) == 0x10000) {
			setting |= 1 << 2;
		}
	}
	for (space = SMS_BANK; space < size; space *= 2) {
	}
	setting |= (space / SMS_BANK - 1) << 5;

	ret = stop(dev, 0);
	if (ret != 0) {
		return ret;
	}
	memset(memory, 0, SMS_RAM_SIZE);
	memcpy(memory + SMS_CART, cart, size);
	/* Nothing is after its end. */
	memset(memory + SMS_CART + size, 0xFF, MAX(space, 0x10000) - size);
	/* The Game Gear leaves the sides as they are. */
	for (int i = 0; i < 3; i++) {
		memset((uint8_t *)config->pictures + i * PICTURE_BUFFER, 0, PICTURE_LINES * PICTURE_LINE);
	}
	sys_write32(setting, config->regs + CART);
	sys_write32(0, config->regs + INPUT);
	return 0;
}

int pano_zx_load(const struct device *dev, enum pano_zx_model model, const uint8_t *rom, size_t size)
{
	const struct machine_pano_config *config = dev->config;
	uint8_t *memory = config->memory;
	bool big = model == PANO_ZX_128K;
	int ret;

	if (!is_kind(dev, KIND_ZX)) {
		return -ENODEV;
	}
	if (size == 0 || size > (big ? 2 * ZX_ROM_SIZE : ZX_ROM_SIZE)) {
		return -EINVAL;
	}
	ret = stop(dev, 0);
	if (ret != 0) {
		return ret;
	}
	memset(memory + ZX_BANK(0), 0, ZX_BANK(8) - ZX_BANK(0));
	memset(memory + ZX_ROM(0), 0, 2 * ZX_ROM_SIZE);
	/* The ROM of a 48K is where a 128K has the same one. */
	memcpy(memory + ZX_ROM(big ? 0 : 1), rom, size);
	sys_write32(big ? ZX_BIG : 0, config->regs + CART);
	pano_zx_set_keys(dev, 0);
	sys_write32(0, config->regs + INPUT);
	return zx_read_tape(memory + ZX_TAPE, ZX_TAPE_MAX, NULL, 0);
}

int pano_zx_set_tape(const struct device *dev, const uint8_t *file, size_t size)
{
	const struct machine_pano_config *config = dev->config;

	return zx_read_tape(config->memory + ZX_TAPE, ZX_TAPE_MAX, file, size);
}

int pano_zx_load_snapshot(const struct device *dev, const uint8_t *file, size_t size)
{
	const struct machine_pano_config *config = dev->config;
	uint32_t setting = sys_read32(config->regs + CART);
	int ret = zx_read_snapshot(config->memory, setting & ZX_BIG, file, size);

	if (ret == 0) {
		sys_write32(setting | ZX_SNAPSHOT, config->regs + CART);
	}
	return ret;
}

void pano_zx_set_keys(const struct device *dev, uint64_t keys)
{
	const struct machine_pano_config *config = dev->config;

	sys_write32((uint32_t)keys, config->regs + KEYS0);
	sys_write32((uint32_t)(keys >> 32), config->regs + KEYS1);
}

void pano_machine_run(const struct device *dev)
{
	const struct machine_pano_config *config = dev->config;

	/* The SDRAM must have what the CPU wrote. */
	__asm__ volatile("fence" ::: "memory");
	sys_write32(CTRL_RUN, config->regs + CTRL);
}

int pano_machine_pause(const struct device *dev)
{
	return stop(dev, CTRL_RUN | CTRL_HOLD);
}

void pano_machine_set_input(const struct device *dev, uint16_t keys)
{
	const struct machine_pano_config *config = dev->config;

	sys_write32(keys, config->regs + INPUT);
}

static int machine_pano_init(const struct device *dev)
{
	const struct machine_pano_config *config = dev->config;

	sys_write32((uint32_t)(uintptr_t)config->memory, config->regs + MEMORY);
	sys_write32(config->pictures, config->regs + PICTURE);
	return 0;
}

#define MACHINE_PANO_DEFINE(n)                                                                     \
	static const struct machine_pano_config config_##n = {                                     \
		.regs = DT_INST_REG_ADDR(n),                                                       \
		.memory = (uint8_t *)DT_INST_PROP(n, memory_address),                              \
		.pictures = DT_INST_PROP(n, picture_address),                                      \
	};                                                                                         \
	DEVICE_DT_INST_DEFINE(n, machine_pano_init, NULL, NULL, &config_##n, POST_KERNEL,          \
			      CONFIG_KERNEL_INIT_PRIORITY_DEVICE, NULL);

DT_INST_FOREACH_STATUS_OKAY(MACHINE_PANO_DEFINE)
