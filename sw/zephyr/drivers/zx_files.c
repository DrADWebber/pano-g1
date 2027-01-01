/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#include "zx_files.h"

#include "archive.h"

#include <errno.h>
#include <stdbool.h>
#include <string.h>

static uint16_t get16(const uint8_t *p)
{
	return (uint16_t)(p[0] | p[1] << 8);
}

static uint32_t get24(const uint8_t *p)
{
	return get16(p) | (uint32_t)p[2] << 16;
}

static void put16(uint8_t *p, uint16_t value)
{
	p[0] = (uint8_t)value;
	p[1] = (uint8_t)(value >> 8);
}

/* Tapes */

#define BLOCK_HEADER 18

struct tape {
	uint8_t *to;
	size_t space;
	size_t used;
};

struct block {
	uint16_t pilot;
	uint16_t pilots;
	uint16_t sync1;
	uint16_t sync2;
	uint16_t zero;
	uint16_t one;
	uint16_t pause;         /* ms */
	uint8_t last_bits;
};

static int add(struct tape *tape, const struct block *block, const uint8_t *data, size_t size)
{
	uint8_t *p = tape->to + tape->used;
	const uint16_t head[] = {block->pilot, block->pilots, block->sync1, block->sync2,
				 block->zero, block->one, block->pause};

	/* There must still be room for the end. */
	if (tape->space - tape->used < 2 * BLOCK_HEADER + size) {
		return -ENOSPC;
	}
	for (size_t i = 0; i < sizeof(head) / sizeof(head[0]); i++) {
		put16(p + 2 * i, head[i]);
	}
	put16(p + 14, (uint16_t)size);
	p[16] = (uint8_t)(size >> 16);
	p[17] = block->last_bits >= 1 && block->last_bits <= 8 ? block->last_bits : 8;
	if (size != 0) {
		memcpy(p + BLOCK_HEADER, data, size);
	}
	tape->used += BLOCK_HEADER + size;
	return 0;
}

/* A block as the ROM saves it. The first byte tells a header from data. */
static int add_standard(struct tape *tape, const uint8_t *data, size_t size, uint16_t pause)
{
	struct block block = {
		.pilot = 2168, .sync1 = 667, .sync2 = 735, .zero = 855, .one = 1710, .pause = pause,
	};

	if (size == 0) {
		return 0;
	}
	block.pilots = data[0] < 128 ? 8063 : 3223;
	return add(tape, &block, data, size);
}

static int read_tap(struct tape *tape, const uint8_t *file, size_t size)
{
	size_t at = 0;

	while (at < size) {
		size_t n;
		int ret;

		if (size - at < 2) {
			return -EINVAL;
		}
		n = get16(file + at);
		at += 2;
		if (size - at < n) {
			return -EINVAL;
		}
		ret = add_standard(tape, file + at, n, 1000);
		if (ret != 0) {
			return ret;
		}
		at += n;
	}
	return 0;
}

/* The size of a .tzx block's body: its fixed part, and what follows. 0 if we do not know the block. */
static size_t tzx_fixed(uint8_t id)
{
	switch (id) {
	case 0x10:
	case 0x12:
	case 0x2A:
		return 4;
	case 0x11:
		return 18;
	case 0x13:
	case 0x21:
	case 0x30:
	case 0x33:
		return 1;
	case 0x14:
		return 10;
	case 0x20:
	case 0x24:
	case 0x31:
	case 0x32:
		return 2;
	case 0x2B:
		return 5;
	case 0x35:
		return 20;
	case 0x5A:
		return 9;
	default:
		return 0;
	}
}

static size_t tzx_more(uint8_t id, const uint8_t *body)
{
	switch (id) {
	case 0x10:
		return get16(body + 2);
	case 0x11:
		return get24(body + 15);
	case 0x13:
		return 2 * (size_t)body[0];
	case 0x14:
		return get24(body + 7);
	case 0x21:
	case 0x30:
		return body[0];
	case 0x31:
		return body[1];
	case 0x32:
		return get16(body);
	case 0x33:
		return 3 * (size_t)body[0];
	case 0x35:
		return get16(body + 16) | (size_t)get16(body + 18) << 16;
	default:
		return 0;
	}
}

static int add_tzx(struct tape *tape, uint8_t id, const uint8_t *body, const uint8_t *data, size_t size)
{
	struct block block = {0};

	switch (id) {
	case 0x10:
		return add_standard(tape, data, size, get16(body));
	case 0x11:
		block.pilot = get16(body);
		block.sync1 = get16(body + 2);
		block.sync2 = get16(body + 4);
		block.zero = get16(body + 6);
		block.one = get16(body + 8);
		block.pilots = get16(body + 10);
		block.last_bits = body[12];
		block.pause = get16(body + 13);
		return add(tape, &block, data, size);
	case 0x12:
		block.pilot = get16(body);
		block.pilots = get16(body + 2);
		return add(tape, &block, NULL, 0);
	case 0x13:
		for (size_t i = 0; i < size; i += 4) {
			block.sync1 = get16(data + i);
			block.sync2 = i + 2 < size ? get16(data + i + 2) : 0;

			int ret = add(tape, &block, NULL, 0);

			if (ret != 0) {
				return ret;
			}
		}
		return 0;
	case 0x14:
		block.zero = get16(body);
		block.one = get16(body + 2);
		block.last_bits = body[4];
		block.pause = get16(body + 5);
		return add(tape, &block, data, size);
	case 0x20:
		block.pause = get16(body);
		return add(tape, &block, NULL, 0);
	default:
		return 0;       /* texts and the like */
	}
}

static int read_tzx(struct tape *tape, const uint8_t *file, size_t size)
{
	size_t at = 10, loop = 0;
	unsigned int rounds = 0;

	while (at < size) {
		uint8_t id = file[at++];
		const uint8_t *body = file + at;
		size_t fixed, more;
		int ret;

		/* The end of a loop, and the end of a group, have no body. */
		if (id == 0x25 || id == 0x22) {
			if (id == 0x25 && rounds > 1) {
				rounds--;
				at = loop;
			}
			continue;
		}
		fixed = tzx_fixed(id);
		if (fixed == 0) {
			return -ENOTSUP;
		}
		if (size - at < fixed) {
			return -EINVAL;
		}
		more = tzx_more(id, body);
		at += fixed;
		if (size - at < more) {
			return -EINVAL;
		}
		ret = add_tzx(tape, id, body, file + at, more);
		if (ret != 0) {
			return ret;
		}
		at += more;
		if (id == 0x24) {
			rounds = get16(body);
			loop = at;
		}
	}
	return 0;
}

int zx_read_tape(uint8_t *to, size_t space, const uint8_t *file, size_t size)
{
	struct tape tape = {.to = to, .space = space};
	bool tzx = size >= 10 && memcmp(file, "ZXTape!\x1A", 8) == 0;
	int ret;

	if (space < BLOCK_HEADER) {
		return -ENOSPC;
	}
	ret = tzx ? read_tzx(&tape, file, size) : read_tap(&tape, file, size);
	memset(to + (ret == 0 ? tape.used : 0), 0, BLOCK_HEADER);
	return ret;
}

/* Snapshots */

#define SNA_HEADER 27
#define SNA_48     (SNA_HEADER + 0xC000)
#define SNA_128    (SNA_48 + 4 + 5 * 0x4000)
#define SNA_128_6  (SNA_48 + 4 + 6 * 0x4000)
#define Z80_HEADER 30
#define PAGE_48    0x30         /* ROM 1, and no more changes */

struct state {
	uint16_t af, bc, de, hl, af2, bc2, de2, hl2, ix, iy, sp, pc;
	uint8_t i, r, im, border, page, selected;
	bool interrupts;
	uint8_t sound[16];
};

/* The program that sets the registers. It must not use the snapshot's memory. */
static void write_start(uint8_t *to, const struct state *s)
{
	enum {
		SOUND = 0x80,           /* the values, after the program */
		STACK = 0x90,
	};
	const uint16_t stack[] = {s->bc2, s->de2, s->hl2, s->af2, s->ix, s->iy, s->bc, s->de, s->hl, s->af};
	const uint8_t im[] = {0x46, 0x56, 0x5E};
	const uint8_t program[] = {
		0xF3,                                   /* DI */
		0x01, 0xFD, 0x7F, 0x3E, s->page,        /* LD BC,7FFD; LD A,page */
		0xED, 0x79,                             /* OUT (C),A */
		0x21, SOUND, 0x00, 0x16, 0x00,          /* LD HL,SOUND; LD D,0 */
		0x01, 0xFD, 0xFF, 0xED, 0x51,           /* next: LD BC,FFFD; OUT (C),D */
		0x06, 0xBF, 0x7E, 0xED, 0x79,           /* LD B,BF; LD A,(HL); OUT (C),A */
		0x23, 0x14, 0xCB, 0x62, 0x28, 0xF0,     /* INC HL; INC D; BIT 4,D; JR Z,next */
		0x06, 0xFF, 0x3E, s->selected,          /* LD B,FF; LD A,selected */
		0xED, 0x79,                             /* OUT (C),A */
		0x3E, s->border, 0xD3, 0xFE,            /* LD A,border; OUT (FE),A */
		0x31, STACK, 0x00,                      /* LD SP,STACK */
		0xC1, 0xD1, 0xE1, 0xD9,                 /* POP BC; POP DE; POP HL; EXX */
		0xF1, 0x08,                             /* POP AF; EX AF,AF' */
		0xDD, 0xE1, 0xFD, 0xE1,                 /* POP IX; POP IY */
		0xC1, 0xD1, 0xE1,                       /* POP BC; POP DE; POP HL */
		0x3E, s->i, 0xED, 0x47,                 /* LD A,i; LD I,A */
		/* R counts the instructions that follow */
		0x3E, (uint8_t)((s->r & 0x80) | ((s->r - 6) & 0x7F)), 0xED, 0x4F, /* LD A,r; LD R,A */
		0xED, im[s->im], 0xF1,                  /* IM im; POP AF */
		0x31, (uint8_t)s->sp, (uint8_t)(s->sp >> 8), /* LD SP,sp */
		s->interrupts ? 0xFB : 0x00,            /* EI or NOP */
		0xC3, (uint8_t)s->pc, (uint8_t)(s->pc >> 8), /* JP pc */
	};

	memset(to, 0, 0x100);
	memcpy(to, program, sizeof(program));
	memcpy(to + SOUND, s->sound, sizeof(s->sound));
	for (size_t i = 0; i < sizeof(stack) / sizeof(stack[0]); i++) {
		put16(to + STACK + 2 * i, stack[i]);
	}
}

static int read_sna(uint8_t *memory, struct state *s, bool *is_big, const uint8_t *file, size_t size)
{
	const uint8_t *data = file + SNA_HEADER;

	*is_big = size != SNA_48;
	s->i = file[0];
	s->hl2 = get16(file + 1);
	s->de2 = get16(file + 3);
	s->bc2 = get16(file + 5);
	s->af2 = get16(file + 7);
	s->hl = get16(file + 9);
	s->de = get16(file + 11);
	s->bc = get16(file + 13);
	s->iy = get16(file + 15);
	s->ix = get16(file + 17);
	s->interrupts = file[19] & 4;
	s->r = file[20];
	s->af = get16(file + 21);
	s->sp = get16(file + 23);
	s->im = file[25];
	s->border = file[26] & 7;
	memcpy(memory + ZX_BANK(5), data, 0x4000);
	memcpy(memory + ZX_BANK(2), data + 0x4000, 0x4000);
	if (*is_big) {
		s->pc = get16(file + SNA_48);
		s->page = file[SNA_48 + 2];
	}
	memcpy(memory + ZX_BANK(s->page & 7), data + 0x8000, 0x4000);
	if (*is_big) {
		data = file + SNA_48 + 4;
		for (int bank = 0; bank < 8; bank++) {
			if (bank != 5 && bank != 2 && bank != (s->page & 7)) {
				if ((size_t)(file + size - data) < 0x4000) {
					return -EINVAL;
				}
				memcpy(memory + ZX_BANK(bank), data, 0x4000);
				data += 0x4000;
			}
		}
	} else {
		/* The address is on the stack, and the original loads a snapshot with RETN. */
		if (s->sp < 0x4000 || s->sp == 0xFFFF) {
			return -EINVAL;
		}
		s->pc = get16(data + s->sp - 0x4000);
		s->sp += 2;
	}
	return 0;
}

/* ED ED n b is n times b. Returns how much of the source it used, or 0. */
static size_t unpack(uint8_t *to, size_t space, const uint8_t *from, size_t size)
{
	size_t at = 0, made = 0;

	while (made < space) {
		if (size - at >= 4 && from[at] == 0xED && from[at + 1] == 0xED) {
			if (space - made < from[at + 2]) {
				return 0;
			}
			memset(to + made, from[at + 3], from[at + 2]);
			made += from[at + 2];
			at += 4;
		} else if (at < size) {
			to[made++] = from[at++];
		} else {
			return 0;
		}
	}
	return at;
}

static int read_z80_banks(uint8_t *memory, bool is_big, const uint8_t *from, size_t size)
{
	while (size >= 3) {
		size_t n = get16(from);
		int bank = from[2] - 3;
		bool plain = n == 0xFFFF;

		from += 3;
		size -= 3;
		n = plain ? 0x4000 : n;
		if (size < n) {
			return -EINVAL;
		}
		/* A 48K has 4 at 0x8000, 5 at 0xC000 and 8 at 0x4000. */
		if (!is_big) {
			bank = bank == 1 ? 2 : bank == 2 ? 0 : bank == 5 ? 5 : -1;
		}
		if (bank >= 0 && bank < 8) {
			if (plain) {
				memcpy(memory + ZX_BANK(bank), from, 0x4000);
			} else if (unpack(memory + ZX_BANK(bank), 0x4000, from, n) == 0) {
				return -EINVAL;
			}
		}
		from += n;
		size -= n;
	}
	return size == 0 ? 0 : -EINVAL;
}

static int read_z80(uint8_t *memory, struct state *s, bool *is_big, const uint8_t *file, size_t size)
{
	uint8_t flags = file[12] == 0xFF ? 1 : file[12];
	size_t more;

	s->af = (uint16_t)(file[0] << 8 | file[1]);
	s->bc = get16(file + 2);
	s->hl = get16(file + 4);
	s->pc = get16(file + 6);
	s->sp = get16(file + 8);
	s->i = file[10];
	s->r = (uint8_t)((file[11] & 0x7F) | flags << 7);
	s->border = flags >> 1 & 7;
	s->de = get16(file + 13);
	s->bc2 = get16(file + 15);
	s->de2 = get16(file + 17);
	s->hl2 = get16(file + 19);
	s->af2 = (uint16_t)(file[21] << 8 | file[22]);
	s->iy = get16(file + 23);
	s->ix = get16(file + 25);
	s->interrupts = file[27] != 0;
	s->im = file[29] & 3;
	*is_big = false;
	if (s->pc != 0) {
		/* The first version: 48 KB in one piece */
		static const uint8_t banks[] = {5, 2, 0};
		uint8_t *ram = memory + ZX_BANK(8);     /* not used by the machine */

		file += Z80_HEADER;
		size -= Z80_HEADER;
		if (flags & 0x20) {
			if (unpack(ram, 0xC000, file, size) == 0) {
				return -EINVAL;
			}
		} else if (size < 0xC000) {
			return -EINVAL;
		} else {
			memcpy(ram, file, 0xC000);
		}
		for (int i = 0; i < 3; i++) {
			memcpy(memory + ZX_BANK(banks[i]), ram + i * 0x4000, 0x4000);
		}
		return 0;
	}

	if (size < Z80_HEADER + 2) {
		return -EINVAL;
	}
	more = get16(file + Z80_HEADER);
	if (more < 23 || size < Z80_HEADER + 2 + more) {
		return -EINVAL;
	}
	s->pc = get16(file + 32);
	switch (file[34]) {
	case 0:
	case 1:
		break;
	case 3:
		*is_big = more == 23;   /* 48K with another interface in version 3 */
		break;
	case 4:
	case 5:
	case 6:
	case 12:
		*is_big = true;
		break;
	default:
		return -ENOTSUP;
	}
	if (*is_big) {
		s->page = file[35];
		s->selected = file[38];
		memcpy(s->sound, file + 39, 16);
	}
	return read_z80_banks(memory, *is_big, file + Z80_HEADER + 2 + more, size - Z80_HEADER - 2 - more);
}

/* One bank of a .szx, plain or as a zlib stream (RFC 1950), which has a header of 2 bytes */
static int read_szx_bank(uint8_t *memory, const uint8_t *data, size_t size)
{
	size_t used, made;
	bool packed;
	int bank;

	if (size < 3) {
		return -EINVAL;
	}
	packed = (data[0] & 1) != 0;
	bank = data[2];
	data += 3;
	size -= 3;
	if (bank > 7 || (packed ? size < 2 || (data[0] & 15) != 8 || (data[1] & 0x20) != 0 : size != 0x4000)) {
		return -EINVAL;
	}
	if (!packed) {
		memcpy(memory + ZX_BANK(bank), data, 0x4000);
		return 0;
	}
	return archive_inflate(data + 2, size - 2, memory + ZX_BANK(bank), 0x4000, &used, &made) == 0 && made == 0x4000 ? 0 : -EINVAL;
}

static void read_szx_registers(struct state *s, const uint8_t *data)
{
	uint16_t *const registers[] = {&s->af, &s->bc, &s->de, &s->hl, &s->af2, &s->bc2,
				       &s->de2, &s->hl2, &s->ix, &s->iy, &s->sp, &s->pc};

	for (size_t i = 0; i < sizeof(registers) / sizeof(registers[0]); i++) {
		*registers[i] = get16(data + 2 * i);
	}
	s->i = data[24];
	s->r = data[25];
	s->interrupts = data[26] != 0;
	s->im = data[28];
}

/* Blocks, each with a name of 4 letters and its length. We need four of them. */
static int read_szx(uint8_t *memory, struct state *s, bool *is_big, const uint8_t *file, size_t size)
{
	bool has_registers = false;

	if (file[6] > 5) {
		return -ENOTSUP;                /* neither 16K to 128K, nor +2 to +3 */
	}
	*is_big = file[6] >= 2;
	file += 8;
	size -= 8;
	while (size >= 8) {
		const uint8_t *data = file + 8;
		size_t length = (size_t)get16(file + 4) | (size_t)get16(file + 6) << 16;
		int ret = 0;

		if (length > size - 8) {
			return -EINVAL;
		}
		if (memcmp(file, "Z80R", 4) == 0) {
			if (length < 29) {
				return -EINVAL;
			}
			read_szx_registers(s, data);
			has_registers = true;
		} else if (memcmp(file, "SPCR", 4) == 0) {
			if (length < 2) {
				return -EINVAL;
			}
			s->border = data[0] & 7;
			s->page = *is_big ? data[1] : PAGE_48;
		} else if (memcmp(file, "AY\0\0", 4) == 0) {
			if (length < 18) {
				return -EINVAL;
			}
			s->selected = data[1] & 15;
			memcpy(s->sound, data + 2, 16);
		} else if (memcmp(file, "RAMP", 4) == 0) {
			ret = read_szx_bank(memory, data, length);
		}
		if (ret != 0) {
			return ret;
		}
		file = data + length;
		size -= 8 + length;
	}
	return has_registers ? 0 : -EINVAL;
}

int zx_read_snapshot(uint8_t *memory, int big, const uint8_t *file, size_t size)
{
	struct state s = {.page = PAGE_48};
	bool is_big;
	int ret;

	if (size == SNA_48 || size == SNA_128 || size == SNA_128_6) {
		ret = read_sna(memory, &s, &is_big, file, size);
	} else if (size >= 8 && memcmp(file, "ZXST", 4) == 0) {
		ret = read_szx(memory, &s, &is_big, file, size);
	} else if (size > Z80_HEADER) {
		ret = read_z80(memory, &s, &is_big, file, size);
	} else {
		return -EINVAL;
	}
	if (ret != 0) {
		return ret;
	}
	/* While the CPU is below 0x0100, it still sees our program. */
	if ((is_big && !big) || s.pc < 0x100) {
		return -ENOTSUP;
	}
	if (s.im > 2) {
		return -EINVAL;
	}
	write_start(memory + ZX_START, &s);
	return 0;
}
