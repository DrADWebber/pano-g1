/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Feeds its input to the terminal's screen, then prints the state, the rows and their colours.
 */

#include <assert.h>
#include <stdio.h>

#include "screen.h"

int main(void)
{
	static struct screen s;
	int c;

	screen_init(&s);
	while ((c = getchar()) != EOF) {
		screen_put(&s, (uint8_t)c);
		assert(s.row < SCREEN_ROWS && s.column <= SCREEN_COLUMNS && s.changed >> SCREEN_ROWS == 0);
	}
	printf("%d %d %d %u\n", s.row + 1, s.column + 1, s.cursor, (unsigned)s.scrolled);
	for (int row = 0; row < SCREEN_ROWS; row++) {
		for (int column = 0; column < SCREEN_COLUMNS; column++) {
			printf("%04x", screen_row(&s, row)[column]);
		}
		printf("\n");
	}
	return 0;
}
