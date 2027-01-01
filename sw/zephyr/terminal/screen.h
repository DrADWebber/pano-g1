/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * The text on a terminal's screen, without any drawing. It knows the usual VT100 and ANSI sequences for the
 * cursor, erasing, inserting, scrolling and 16 colours, and ignores all others.
 */

#ifndef SCREEN_H_
#define SCREEN_H_

#include <stdbool.h>
#include <stdint.h>

#define SCREEN_COLUMNS 80
#define SCREEN_ROWS    30
#define SCREEN_PARAMS  8

/* Bits 7:0 are the character, 11:8 its colour and 15:12 the background. */
typedef uint16_t screen_cell;

struct screen {
	screen_cell cells[SCREEN_ROWS][SCREEN_COLUMNS];
	uint8_t order[SCREEN_ROWS];     /* where each row is in cells, so that scrolling moves no text */
	uint32_t changed;               /* one bit for each row */
	uint32_t scrolled;              /* rows that have left at the top, for the one who draws */
	uint8_t row, column;            /* the column can be SCREEN_COLUMNS: the next character starts a row */
	uint8_t saved_row, saved_column;
	bool cursor;
	uint8_t colour, background;
	bool bold, reverse;
	uint8_t state;
	bool private;
	uint8_t count;                  /* of parameters */
	uint16_t params[SCREEN_PARAMS];
};

void screen_init(struct screen *s);

/* A const screen would give const cells, but the caller may write them. */
/* cppcheck-suppress constParameterPointer */
static inline screen_cell *screen_row(struct screen *s, int row)
{
	return s->cells[s->order[row]];
}

/* "\n" also returns to the first column, as programs expect of a console. */
void screen_put(struct screen *s, uint8_t c);

#endif
