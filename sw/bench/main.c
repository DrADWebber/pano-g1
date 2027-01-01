/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Measures how fast the CPU does typical work with its code and data in either memory. "make bench" runs
 * it. Each line gives the clocks for one kind of work.
 */

#include <stdint.h>
#include <stddef.h>

#define UART(n) (*(volatile uint32_t *)(0x40000000u + 4 * (n)))
#define N 4096

static uint32_t buf_a[N / 4], buf_b[N / 4];
static uint32_t heap[256];
static volatile uint32_t sink;

static uint32_t cycles(void)
{
	uint32_t v;

	__asm__ volatile("csrr %0, mcycle" : "=r"(v));
	return v;
}

static void put(char c)
{
	while (!(UART(5) & 0x20)) {
	}
	UART(0) = (uint8_t)c;
}

static void print(const char *s)
{
	while (*s) {
		put(*s++);
	}
}

static void print_dec(uint32_t v)
{
	char s[11];
	int n = 0;

	do {
		s[n++] = (char)('0' + v % 10);
		v /= 10;
	} while (v);
	while (n) {
		put(s[--n]);
	}
}

/* Plain word copy, as a good memcpy would do it */
static void __attribute__((noinline)) copy_words(uint32_t *d, const uint32_t *s, size_t n)
{
	for (const uint32_t *end = s + n / 4; s != end; s += 4, d += 4) {
		uint32_t a = s[0], b = s[1], c = s[2], e = s[3];

		d[0] = a;
		d[1] = b;
		d[2] = c;
		d[3] = e;
	}
}

static void __attribute__((noinline)) fill_words(uint32_t *d, uint32_t v, size_t n)
{
	for (uint32_t *end = d + n / 4; d != end; d += 4) {
		d[0] = v;
		d[1] = v;
		d[2] = v;
		d[3] = v;
	}
}

/* The checksum of IP packets, 16 bits at a time */
static uint32_t __attribute__((noinline)) checksum(const uint16_t *p, size_t n)
{
	uint32_t sum = 0;

	for (; n; n -= 2) {
		sum += *p++;
	}
	return sum;
}

/* 8-bit pixels to 16-bit pixels through a palette, as a display program does */
static void __attribute__((noinline)) expand(uint16_t *d, const uint8_t *s, const uint16_t *palette, size_t n)
{
	while (n--) {
		*d++ = palette[*s++];
	}
}

/* A sort: branches, and small data that is used again and again */
static void __attribute__((noinline)) heap_sort(uint32_t *a, int n)
{
	for (int start = n / 2 - 1, end = n; end > 1;) {
		int root;
		uint32_t v;

		if (start >= 0) {
			root = start--;
			v = a[root];
		} else {
			v = a[--end];
			a[end] = a[0];
			root = 0;
		}
		for (int child = 2 * root + 1; child < end; child = 2 * root + 1) {
			child += child + 1 < end && a[child + 1] > a[child];
			if (a[child] <= v) {
				break;
			}
			a[root] = a[child];
			root = child;
		}
		a[root] = v;
	}
}

/* Function calls that keep everything on the stack */
static uint32_t __attribute__((noinline)) fib(uint32_t n)
{
	return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

static void report(const char *name, uint32_t start)
{
	uint32_t taken = cycles() - start;

	print(name);
	put(' ');
	print_dec(taken);
	put('\n');
}

int main(void)
{
	uint32_t start, x = 1;

	UART(3) = 0x83;
	UART(0) = 1;
	UART(1) = 0;
	UART(3) = 0x03;
	UART(2) = 0x07;
	__asm__ volatile("csrw mcountinhibit, zero");

	for (int i = 0; i < 256; i++) {
		x = x * 1664525u + 1013904223u;
		heap[i] = x;
	}
	start = cycles();
	copy_words(buf_b, buf_a, N);
	report("copy_4k", start);
	start = cycles();
	fill_words(buf_a, x, N);
	report("fill_4k", start);
	start = cycles();
	sink = checksum((const uint16_t *)buf_a, 1500);
	report("checksum_1500", start);
	start = cycles();
	expand((uint16_t *)buf_b, (const uint8_t *)buf_a, (const uint16_t *)heap, 1024);
	report("expand_1k_pixels", start);
	start = cycles();
	heap_sort(heap, 256);
	report("sort_256", start);
	start = cycles();
	sink = fib(15);
	report("calls_fib15", start);
	print("done\n");
	return 0;
}
