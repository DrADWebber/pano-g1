/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * memcpy and memset by words. The ones in the toolchain's C library work a byte at a time.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* Without this, the compiler turns the loops into calls of the functions themselves. */
#define PLAIN_LOOPS __attribute__((optimize("O2", "no-tree-loop-distribute-patterns")))

typedef uint32_t __attribute__((may_alias)) word_t;

PLAIN_LOOPS void *memcpy(void *restrict dst, const void *restrict src, size_t n)
{
	uint8_t *d = dst;
	const uint8_t *s = src;

	if (n >= 16) {
		uint32_t shift;

		for (; ((uintptr_t)d & 3) != 0; n--) {
			*d++ = *s++;
		}
		shift = 8 * ((uintptr_t)s & 3);
		if (shift == 0) {
			for (; n >= 16; n -= 16, d += 16, s += 16) {
				uint32_t a = ((const word_t *)s)[0], b = ((const word_t *)s)[1];
				uint32_t c = ((const word_t *)s)[2], e = ((const word_t *)s)[3];

				((word_t *)d)[0] = a;
				((word_t *)d)[1] = b;
				((word_t *)d)[2] = c;
				((word_t *)d)[3] = e;
			}
			for (; n >= 4; n -= 4, d += 4, s += 4) {
				*(word_t *)d = *(const word_t *)s;
			}
		} else {
			/* Whole words of the source, shifted into place. This never reads a word without a wanted byte. */
			const word_t *w = (const word_t *)(s - shift / 8);
			uint32_t low = *w++;

			for (; n >= 4; n -= 4, d += 4, s += 4) {
				uint32_t high = *w++;

				*(word_t *)d = low >> shift | high << (32 - shift);
				low = high;
			}
		}
	}
	while (n-- != 0) {
		*d++ = *s++;
	}
	return dst;
}

PLAIN_LOOPS void *memset(void *dst, int value, size_t n)
{
	uint8_t *d = dst;

	if (n >= 16) {
		uint32_t word = (uint8_t)value * 0x01010101u;

		for (; ((uintptr_t)d & 3) != 0; n--) {
			*d++ = (uint8_t)value;
		}
		for (; n >= 16; n -= 16, d += 16) {
			((word_t *)d)[0] = word;
			((word_t *)d)[1] = word;
			((word_t *)d)[2] = word;
			((word_t *)d)[3] = word;
		}
	}
	while (n-- != 0) {
		*d++ = (uint8_t)value;
	}
	return dst;
}
