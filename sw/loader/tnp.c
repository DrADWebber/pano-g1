/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Device side of the Pano flash protocol, as described in docs/spec/README.md.
 *
 * Each request is handled once. If the host repeats one because our reply was lost, it gets the same
 * reply again.
 */

#include "flash.h"
#include "tnp.h"

enum { SYN = 0x80, ACK = 0x40, RST = 0x10, DGRAM = 0x08 };
enum { CFG_READ = 0, CFG_READ_RESP = 2, MEM_READ = 3, MEM_WRITE = 4, MEM_READ_RESP = 5 };

enum {
	CFG_BOARD_ID = 0x00,
	CFG_FPGA_REV = 0x01,
	CFG_MAC_HI   = 0x10,
	CFG_MAC_LO   = 0x11,
};

enum {
	REG_SPI_UNLOCK = 0x00FC,
	REG_SPI_DATA   = 0x5000,
	REG_SPI_ADDR   = 0x5001,
	REG_SPI_ERASE  = 0x5002,
};

#define BOARD_ID 0x00050000u    /* the same board as the stock firmware reports */
#define FPGA_REV 0x01000001u    /* 256.1: stock revisions are far lower */

#define HEADER     8
#define REPLY_SIZE 12           /* one value */
#define MAX_REPLY  1200

static uint32_t reply_buffer[FRAME_WORDS(HEADER + MAX_REPLY)];
static uint32_t short_buffer[FRAME_WORDS(HEADER + REPLY_SIZE)];
#define PAYLOAD(buffer) ((uint8_t *)(buffer) + 2 + UDP_PAYLOAD)

static struct {
	bool open;
	bool unlocked;
	struct peer peer;
	uint16_t rx_seq, tx_seq;
	size_t reply_frame;     /* size of the last reply, or 0 */
	uint32_t word;          /* flash address in words */
} session;

static bool same_peer(const struct peer *a, const struct peer *b)
{
	return a->ip == b->ip && a->port == b->port;
}

/* Sends "size" bytes that are already in the buffer after the header. Returns the frame size. */
static size_t send(uint32_t *buffer, const struct peer *to, uint8_t flags, uint16_t seq, size_t size)
{
	uint8_t *h = PAYLOAD(buffer);
	size_t frame;

	h[0] = 1;
	h[1] = flags;
	put16(h + 2, (uint32_t)seq << 4 | session.rx_seq >> 8);
	put32(h + 4, (uint32_t)(session.rx_seq & 0xFF) << 24);
	frame = net_udp_build(buffer, to, TNP_PORT, HEADER + size);
	net_send(buffer, frame);
	return frame;
}

static size_t add_value(uint8_t *out, uint8_t op, uint32_t addr, uint16_t tid, uint32_t value)
{
	put16(out, REPLY_SIZE - 2);
	put32(out + 2, (uint32_t)op << 28 | addr);
	put16(out + 6, tid);
	put32(out + 8, value);
	return REPLY_SIZE;
}

static uint32_t read_config(uint32_t addr)
{
	switch (addr) {
	case CFG_BOARD_ID:
		return BOARD_ID;
	case CFG_FPGA_REV:
		return FPGA_REV;
	case CFG_MAC_HI:
		return get16(net_mac);
	case CFG_MAC_LO:
		return get32(net_mac + 2);
	default:
		return 0;
	}
}

static uint32_t read_register(uint32_t addr)
{
	uint8_t word[4];

	switch (addr) {
	case REG_SPI_DATA:
		flash_read(session.word * 4, word, 4);
		return get32(word);
	case REG_SPI_ADDR:
		return session.word;
	case REG_SPI_UNLOCK:
		return session.unlocked;
	default:
		return 0xFFFFFFFFu;
	}
}

static void write_register(uint32_t addr, uint32_t value)
{
	if (addr == REG_SPI_UNLOCK) {
		session.unlocked = value & 1;
		if (session.unlocked) {
			flash_unprotect();
		}
	} else if (addr == REG_SPI_ADDR) {
		session.word = value & 0x3FFFF;
	} else if (addr == REG_SPI_DATA && session.unlocked) {
		uint8_t word[4];

		put32(word, value);
		flash_is_changing();
		flash_program(session.word * 4, word, 4);
	} else if (addr == REG_SPI_ERASE && session.unlocked) {
		flash_is_changing();
		flash_erase_start(session.word * 4);
	}
}

/* Finds the next message in p[0..n]. Returns its total size, or 0 at the end. */
static size_t next_message(const uint8_t *p, size_t n, bool *usable)
{
	size_t size;

	if (n < 2) {
		return 0;
	}
	size = get16(p) & 0x7FF;
	if (2 + size > n) {
		return 0;
	}
	*usable = get16(p) >> 11 == 0 && size >= 6;    /* endpoint 0 */
	return 2 + size;
}

/* True if the packet needs the flash, which cannot answer during an erase. */
static bool uses_flash(const uint8_t *p, size_t n)
{
	size_t size;
	bool usable;

	while ((size = next_message(p, n, &usable)) != 0) {
		uint8_t op = p[2] >> 4;

		if (usable && (op == MEM_READ || op == MEM_WRITE)) {
			return true;
		}
		p += size;
		n -= size;
	}
	return false;
}

/* Handles each message and collects the replies. Returns their size. */
static size_t handle_messages(const uint8_t *p, size_t n, uint8_t *out, size_t room, bool config_only)
{
	size_t size, used = 0;
	bool usable;

	while ((size = next_message(p, n, &usable)) != 0) {
		uint8_t op = p[2] >> 4;
		uint32_t addr = get32(p + 2) & 0xFFFFFF;
		uint16_t tid = get16(p + 6);
		bool space = used + REPLY_SIZE <= room;

		if (!usable) {
			/* skip it */
		} else if (op == CFG_READ && space) {
			used += add_value(out + used, CFG_READ_RESP, addr, tid, read_config(addr));
		} else if (config_only) {
			/* skip it */
		} else if (op == MEM_READ && space) {
			used += add_value(out + used, MEM_READ_RESP, addr, tid, read_register(addr));
		} else if (op == MEM_WRITE && size >= REPLY_SIZE) {
			write_register(addr, get32(p + 8));
		}
		p += size;
		n -= size;
	}
	return used;
}

static void receive_data(uint16_t seq, const uint8_t *p, size_t n)
{
	size_t size;

	if (seq == session.rx_seq) {            /* a repeat */
		if (session.reply_frame) {
			net_send(reply_buffer, session.reply_frame);
		}
		return;
	}
	if (seq != ((session.rx_seq + 1) & 0xFFF)) {
		return;
	}
	/* Leave the packet unanswered during an erase. The host repeats it until the flash is ready. */
	if (uses_flash(p, n) && flash_busy()) {
		return;
	}
	session.rx_seq = seq;
	size = handle_messages(p, n, PAYLOAD(reply_buffer) + HEADER, MAX_REPLY, false);
	if (size) {
		session.tx_seq = (session.tx_seq + 1) & 0xFFF;
	}
	session.reply_frame = send(reply_buffer, &session.peer, ACK, session.tx_seq, size);
}

void tnp_receive(const struct peer *from, const uint8_t *p, size_t n)
{
	uint8_t flags;
	uint16_t seq;

	if (n < HEADER || p[0] != 1) {
		return;
	}
	flags = p[1];
	seq = get16(p + 2) >> 4;
	p += HEADER;
	n -= HEADER;

	if (flags & DGRAM) {
		/* Discovery, outside any session */
		size_t size = handle_messages(p, n, PAYLOAD(short_buffer) + HEADER, REPLY_SIZE, true);

		if (size) {
			send(short_buffer, from, DGRAM, 0, size);
		}
	} else if (flags & SYN) {
		stay_in_loader();
		memset(&session, 0, sizeof(session));
		session.open = true;
		session.peer = *from;
		session.rx_seq = seq;
		session.tx_seq = 100;
		send(short_buffer, from, SYN | ACK, session.tx_seq, 0);
	} else if (flags & RST) {
		if (session.open && same_peer(from, &session.peer)) {
			session.open = false;
		}
	} else if (!session.open || !same_peer(from, &session.peer)) {
		send(short_buffer, from, RST, 0, 0);
	} else if (n) {
		receive_data(seq, p, n);
	}
}
