/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#include "screen.h"

#include <stddef.h>
#include <string.h>

enum { TEXT, ESCAPE, SEQUENCE, SKIP_ONE, TITLE, TITLE_ESCAPE };

#define DEFAULT_COLOUR 7

static int limit(int value, int low, int high)
{
	return value < low ? low : value > high ? high : value;
}

static screen_cell blank(const struct screen *s)
{
	return (screen_cell)(' ' | s->colour << 8 | s->background << 12);
}

static void clear(struct screen *s, int row, int from, int to)
{
	screen_cell *cells = screen_row(s, row);
	screen_cell empty = blank(s);

	for (int i = from; i < to; i++) {
		cells[i] = empty;
	}
	s->changed |= 1u << row;
}

static void clear_rows(struct screen *s, int from, int to)
{
	for (int row = from; row < to; row++) {
		clear(s, row, 0, SCREEN_COLUMNS);
	}
}

/* Moves the rows from top to the bottom of the screen, up or down. */
static void scroll(struct screen *s, int top, int count, bool up)
{
	uint8_t before[SCREEN_ROWS];
	int rows = SCREEN_ROWS - top;

	memcpy(before, s->order, sizeof(before));
	for (int i = 0; i < rows; i++) {
		int from = i + (up ? count : rows - count);

		s->order[top + i] = before[top + (from < rows ? from : from - rows)];
	}
	if (up) {
		clear_rows(s, SCREEN_ROWS - count, SCREEN_ROWS);
	} else {
		clear_rows(s, top, top + count);
	}
	s->changed |= (uint32_t)(((1ull << SCREEN_ROWS) - 1) & ~((1ull << top) - 1));
	if (up && top == 0) {
		s->scrolled += (uint32_t)count;
	}
}

static void new_line(struct screen *s)
{
	if (s->row == SCREEN_ROWS - 1) {
		scroll(s, 0, 1, true);
	} else {
		s->row++;
	}
}

static void put_character(struct screen *s, uint8_t c)
{
	uint8_t front = s->bold ? s->colour | 8 : s->colour;
	uint8_t back = s->background;

	if (s->column == SCREEN_COLUMNS) {
		s->column = 0;
		new_line(s);
	}
	if (s->reverse) {
		uint8_t swap = front;

		front = back;
		back = swap;
	}
	screen_row(s, s->row)[s->column++] = (screen_cell)(c | front << 8 | back << 12);
	s->changed |= 1u << s->row;
}

static void set_colours(struct screen *s)
{
	for (int i = 0; i < s->count; i++) {
		int n = s->params[i];

		if (n == 0) {
			s->colour = DEFAULT_COLOUR;
			s->background = 0;
			s->bold = s->reverse = false;
		} else if (n == 1) {
			s->bold = true;
		} else if (n == 22) {
			s->bold = false;
		} else if (n == 7 || n == 27) {
			s->reverse = n == 7;
		} else if (n >= 30 && n <= 37) {
			s->colour = (uint8_t)(n - 30);
		} else if (n == 39) {
			s->colour = DEFAULT_COLOUR;
		} else if (n >= 40 && n <= 47) {
			s->background = (uint8_t)(n - 40);
		} else if (n == 49) {
			s->background = 0;
		} else if (n >= 90 && n <= 97) {
			s->colour = (uint8_t)(n - 90 + 8);
		} else if (n >= 100 && n <= 107) {
			s->background = (uint8_t)(n - 100 + 8);
		} else if (n == 38 || n == 48) {
			return;         /* 256 colours or more: the rest are not separate codes */
		}
	}
}

static void sequence(struct screen *s, uint8_t c)
{
	int first = s->params[0], count = first == 0 ? 1 : first;
	int column = limit(s->column, 0, SCREEN_COLUMNS - 1);
	screen_cell *cells = screen_row(s, s->row);
	int right = SCREEN_COLUMNS - column, below = SCREEN_ROWS - s->row;

	if (s->private) {
		if (first == 25 && (c == 'h' || c == 'l')) {
			s->cursor = c == 'h';
		}
		return;
	}
	switch (c) {
	case 'A':
	case 'F':
		s->row = (uint8_t)limit(s->row - count, 0, SCREEN_ROWS - 1);
		s->column = (uint8_t)(c == 'F' ? 0 : column);
		break;
	case 'B':
	case 'E':
		s->row = (uint8_t)limit(s->row + count, 0, SCREEN_ROWS - 1);
		s->column = (uint8_t)(c == 'E' ? 0 : column);
		break;
	case 'C':
		s->column = (uint8_t)limit(column + count, 0, SCREEN_COLUMNS - 1);
		break;
	case 'D':
		s->column = (uint8_t)limit(column - count, 0, SCREEN_COLUMNS - 1);
		break;
	case 'G':
		s->column = (uint8_t)limit(count - 1, 0, SCREEN_COLUMNS - 1);
		break;
	case 'd':
		s->row = (uint8_t)limit(count - 1, 0, SCREEN_ROWS - 1);
		break;
	case 'H':
	case 'f':
		s->row = (uint8_t)limit(count - 1, 0, SCREEN_ROWS - 1);
		s->column = (uint8_t)limit(s->params[1] - 1, 0, SCREEN_COLUMNS - 1);
		break;
	case 'J':
		if (first == 0) {
			clear(s, s->row, column, SCREEN_COLUMNS);
			clear_rows(s, s->row + 1, SCREEN_ROWS);
		} else if (first == 1) {
			clear_rows(s, 0, s->row);
			clear(s, s->row, 0, column + 1);
		} else {
			clear_rows(s, 0, SCREEN_ROWS);
		}
		break;
	case 'K':
		if (first <= 2) {
			clear(s, s->row, first == 0 ? column : 0, first == 1 ? column + 1 : SCREEN_COLUMNS);
		}
		break;
	case 'X':
		clear(s, s->row, column, column + limit(count, 0, right));
		break;
	case 'P':
		count = limit(count, 0, right);
		memmove(&cells[column], &cells[column + count], (size_t)(right - count) * sizeof(*cells));
		clear(s, s->row, SCREEN_COLUMNS - count, SCREEN_COLUMNS);
		break;
	case '@':
		count = limit(count, 0, right);
		memmove(&cells[column + count], &cells[column], (size_t)(right - count) * sizeof(*cells));
		clear(s, s->row, column, column + count);
		break;
	case 'L':
	case 'M':
		scroll(s, s->row, limit(count, 0, below), c == 'M');
		break;
	case 'S':
	case 'T':
		scroll(s, 0, limit(count, 0, SCREEN_ROWS), c == 'S');
		break;
	case 'm':
		set_colours(s);
		break;
	case 's':
		s->saved_row = s->row;
		s->saved_column = s->column;
		break;
	case 'u':
		s->row = s->saved_row;
		s->column = s->saved_column;
		break;
	default:
		break;
	}
}

static void escape(struct screen *s, uint8_t c)
{
	s->state = TEXT;
	switch (c) {
	case '[':
		s->state = SEQUENCE;
		s->private = false;
		s->count = 1;
		memset(s->params, 0, sizeof(s->params));
		break;
	case ']':
		s->state = TITLE;
		break;
	case '(':
	case ')':
	case '#':
		s->state = SKIP_ONE;
		break;
	case '7':
		s->saved_row = s->row;
		s->saved_column = s->column;
		break;
	case '8':
		s->row = s->saved_row;
		s->column = s->saved_column;
		break;
	case 'D':
		new_line(s);
		break;
	case 'E':
		s->column = 0;
		new_line(s);
		break;
	case 'M':
		if (s->row == 0) {
			scroll(s, 0, 1, false);
		} else {
			s->row--;
		}
		break;
	case 'c':
		screen_init(s);
		break;
	default:
		break;
	}
}

static void control(struct screen *s, uint8_t c)
{
	switch (c) {
	case '\n':
	case '\v':
	case '\f':
		s->column = 0;
		new_line(s);
		break;
	case '\r':
		s->column = 0;
		break;
	case '\b':
		s->column = (uint8_t)limit(s->column - 1, 0, SCREEN_COLUMNS - 1);
		break;
	case '\t':
		s->column = (uint8_t)limit((s->column | 7) + 1, 0, SCREEN_COLUMNS - 1);
		break;
	case 0x18:
	case 0x1A:
		s->state = TEXT;
		break;
	case 0x1B:
		s->state = ESCAPE;
		break;
	default:
		break;
	}
}

void screen_put(struct screen *s, uint8_t c)
{
	if (s->state == TITLE || s->state == TITLE_ESCAPE) {
		/* Ends with BEL or ESC \ */
		if (c == 0x07 || c == 0x18 || c == 0x1A || (s->state == TITLE_ESCAPE && c == '\\')) {
			s->state = TEXT;
		} else {
			s->state = c == 0x1B ? TITLE_ESCAPE : TITLE;
		}
	} else if (c < ' ') {
		control(s, c);          /* also in the middle of a sequence */
	} else if (s->state == TEXT) {
		if (c != 0x7F) {
			put_character(s, c);
		}
	} else if (s->state == ESCAPE) {
		escape(s, c);
	} else if (s->state == SKIP_ONE) {
		s->state = TEXT;
	} else if (c >= '0' && c <= '9') {
		uint16_t *param = &s->params[s->count - 1];

		*param = (uint16_t)limit(*param * 10 + c - '0', 0, 9999);
	} else if (c == ';') {
		if (s->count < SCREEN_PARAMS) {
			s->count++;
		}
	} else if (c >= 0x3C && c <= 0x3F) {
		s->private = true;
	} else if (c >= 0x40) {
		s->state = TEXT;
		sequence(s, c);
	}
}

void screen_init(struct screen *s)
{
	*s = (struct screen){.cursor = true, .colour = DEFAULT_COLOUR};
	for (int row = 0; row < SCREEN_ROWS; row++) {
		s->order[row] = (uint8_t)row;
	}
	clear_rows(s, 0, SCREEN_ROWS);
}
