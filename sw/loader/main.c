/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Network flash loader for the Pano Logic G1. It runs from ROM at every reset. It answers on the network
 * for a few seconds, then starts Zephyr from the flash. See docs/spec/README.md.
 */

#include "flash.h"
#include "net.h"

#define IMAGE_MAGIC    0x5A314750u      /* "PG1Z" */
#define IDENTITY_MAGIC 0x4D314750u      /* "PG1M" */
#define IMAGE_ADDRESS  0x80000000u      /* the start of the SDRAM */
#define IMAGE_MAX      0x2FF00u         /* the space for it in the flash */
#define IMAGE_DATA     (FLASH_IMAGE + 0x100u)
#define IMAGE_STEP     0x2000u          /* loaded between two feeds of the watchdog */

#define NO_LINK_MS     5000             /* how long to wait for a network cable */
#define NO_ADDRESS_MS  12000            /* and then for an address */
#define WINDOW_MS      5000             /* time to be contacted once there is an address */
#define CRASH_WINDOW_MS 60000           /* the same after a watchdog reset */

struct image_header {
	uint32_t magic;
	uint32_t size;
	uint32_t entry;
	uint32_t image_crc;
	uint32_t header_crc;            /* of the fields above */
};

struct identity {
	uint32_t magic;
	uint8_t mac[6];
	uint8_t zero[2];
	uint32_t crc;                   /* of the fields above */
};

/* Set when the flash is being changed. It survives a watchdog reset, so that a half-written flash can
 * always be repaired. After a power cut the FPGA fills RAM with zeros.
 */
#define FLASH_TOUCHED 0x464C5348u
static uint32_t flash_touched __attribute__((section(".noinit")));
static bool stay;

void *memcpy(void *dst, const void *src, size_t n)
{
	uint8_t *d = dst;
	const uint8_t *s = src;

	while (n--) {
		*d++ = *s++;
	}
	return dst;
}

void *memset(void *dst, int c, size_t n)
{
	uint8_t *d = dst;

	while (n--) {
		*d++ = (uint8_t)c;
	}
	return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
	const uint8_t *x = a, *y = b;

	for (; n; n--, x++, y++) {
		if (*x != *y) {
			return *x - *y;
		}
	}
	return 0;
}

/* The usual CRC-32, as in zlib. Start with crc = 0. */
uint32_t crc32(uint32_t crc, const uint8_t *p, size_t n)
{
	static const uint32_t table[16] = {
		0x00000000, 0x1DB71064, 0x3B6E20C8, 0x26D930AC, 0x76DC4190, 0x6B6B51F4, 0x4DB26158,
		0x5005713C, 0xEDB88320, 0xF00F9344, 0xD6D6A3E8, 0xCB61B38C, 0x9B64C2B0, 0x86D3D2D4,
		0xA00AE278, 0xBDBDF21C,
	};

	crc = ~crc;
	while (n--) {
		crc ^= *p++;
		crc = crc >> 4 ^ table[crc & 15];
		crc = crc >> 4 ^ table[crc & 15];
	}
	return ~crc;
}

void print(const char *s)
{
	for (; *s; s++) {
		if (*s == '\n') {
			while (!(UART_LSR & 0x20)) {
			}
			UART_THR = '\r';
		}
		while (!(UART_LSR & 0x20)) {
		}
		UART_THR = (uint8_t)*s;
	}
}

void print_hex(uint32_t v, int digits)
{
	char s[2] = {0, 0};

	while (digits--) {
		s[0] = "0123456789abcdef"[v >> digits * 4 & 15];
		print(s);
	}
}

void print_ip(uint32_t ip)
{
	char s[2] = {0, 0};

	for (int shift = 24; shift >= 0; shift -= 8) {
		uint32_t v = ip >> shift & 255;

		if (v >= 100) {
			s[0] = (char)('0' + v / 100);
			print(s);
		}
		if (v >= 10) {
			s[0] = (char)('0' + v / 10 % 10);
			print(s);
		}
		s[0] = (char)('0' + v % 10);
		print(s);
		if (shift) {
			print(".");
		}
	}
}

void feed_watchdog(void)
{
	WDT_CSR0 = WDT_ENABLE | WDT_WDS;
}

_Noreturn void restart(void)
{
	WDT_WIDTH = 0;
	feed_watchdog();
	for (;;) {
	}
}

void stay_in_loader(void)
{
	stay = true;
}

void flash_is_changing(void)
{
	flash_touched = FLASH_TOUCHED;
	stay = true;
}

static void read_identity(void)
{
	struct identity id;

	flash_read(FLASH_IDENTITY, (uint8_t *)&id, sizeof(id));
	if (id.magic == IDENTITY_MAGIC && !(id.mac[0] & 1) &&
	    id.crc == crc32(0, (const uint8_t *)&id, offsetof(struct identity, crc))) {
		memcpy(net_mac, id.mac, 6);
	} else {
		/* A locally administered address. It only works for one G1 per network. */
		memcpy(net_mac, "\x02PANOG", 6);
		print("no identity in flash\n");
	}
	print("mac ");
	print_hex(get16(net_mac), 4);
	print_hex(get32(net_mac + 2), 8);
	print("\n");
}

/* Copies Zephyr to the SDRAM and checks it there, so this also finds a faulty SDRAM. Returns its entry
 * point, or -1.
 */
static uint32_t load_image(void)
{
	struct image_header h;
	uint32_t crc = 0;

	flash_read(FLASH_IMAGE, (uint8_t *)&h, sizeof(h));
	if (h.magic != IMAGE_MAGIC ||
	    h.header_crc != crc32(0, (const uint8_t *)&h, offsetof(struct image_header, header_crc)) ||
	    h.size > IMAGE_MAX || h.entry >= h.size) {
		print("no image\n");
		return UINT32_MAX;
	}
	/* In pieces, because a large image takes long enough to worry the watchdog. */
	for (uint32_t done = 0, size; done < h.size; done += size) {
		uint8_t *to = (uint8_t *)IMAGE_ADDRESS + done;

		size = h.size - done < IMAGE_STEP ? h.size - done : IMAGE_STEP;
		feed_watchdog();
		flash_read(IMAGE_DATA + done, to, size);
		crc = crc32(crc, to, size);
	}
	if (crc != h.image_crc) {
		print("image is damaged\n");
		return UINT32_MAX;
	}
	print("image ok\n");
	return h.entry;
}

/* Zephyr inherits a running watchdog. If it does not get as far as taking over, we are back here. */
static _Noreturn void start_image(uint32_t entry)
{
	print("starting\n");
	net_stop();
	while (!(UART_LSR & 0x40)) {
	}
	GPIO_OUT = 0;
	flash_stop();
	feed_watchdog();
	__asm__ volatile("fence.i\n jr %0" :: "r"(IMAGE_ADDRESS + entry));
	__builtin_unreachable();
}

int main(void)
{
	bool crashed = WDT_CSR0 & WDT_WRS;
	bool had_link = false, had_address = false;
	uint32_t entry;
	uint64_t deadline;

	WDT_WIDTH = WDT_BITS;
	feed_watchdog();

	/* 115200 baud, 8 data bits */
	UART_LCR = 0x83;
	UART_THR = 13;
	UART_DLM = 0;
	UART_DLF = 36;
	UART_LCR = 0x03;
	UART_FCR = 0x07;
	GPIO_OUT = LED_BLUE;

	print("\nPano G1 loader 1\n");
	stay = (GPIO_IN & BUTTON) != 0 || flash_touched == FLASH_TOUCHED;
	if (crashed) {
		print("restarted by the watchdog\n");
	}
	flash_init();
	read_identity();
	entry = load_image();
	if (entry == UINT32_MAX) {
		stay = true;
		GPIO_OUT = LED_BLUE | LED_RED;
	}
	net_init();

	deadline = after_ms(NO_LINK_MS);
	for (;;) {
		feed_watchdog();
		net_poll();
		if (!had_link && net_link()) {
			had_link = true;
			deadline = after_ms(NO_ADDRESS_MS);
		}
		if (!had_address && net_ip != 0) {
			had_address = true;
			deadline = after_ms(crashed ? CRASH_WINDOW_MS : WINDOW_MS);
		}
		if (!stay && now() > deadline) {
			start_image(entry);
		}
	}
}
