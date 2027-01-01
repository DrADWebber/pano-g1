/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Shows the console on the monitor, as 80x30 characters.
 *
 * Whoever prints only leaves the text in a buffer, because that can be an interrupt. A thread takes all that is
 * there, works out what the screen should look like, and draws the difference. If much text comes at once, it
 * scrolls once for many lines. The thread comes before ordinary ones, so that the screen does not stand still when
 * they are busy, but it rests after each update to leave them most of the time.
 */

#include <pano/display.h>
#include <pano/dma.h>
#include <pano/terminal.h>
#include <string.h>
#include <zephyr/display/cfb.h>
#include <zephyr/drivers/display.h>
#include <zephyr/init.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log_backend.h>
#include <zephyr/logging/log_backend_std.h>
#include <zephyr/logging/log_ctrl.h>
#include <zephyr/logging/log_output.h>
#include <zephyr/sys/libc-hooks.h>
#include <zephyr/sys/printk-hooks.h>
#include <zephyr/sys/ring_buffer.h>

#include "screen.h"

#define GLYPH_WIDTH  8
#define GLYPH_HEIGHT 16
#define WIDTH        (SCREEN_COLUMNS * GLYPH_WIDTH)
#define ROW_BYTES    (WIDTH * GLYPH_HEIGHT)
#define FIRST_CHAR   ' '
#define NUM_CHARS    95
#define TEXT_MAX     4096       /* between two updates, so that other threads need not wait for long */

BUILD_ASSERT(DT_PROP(DT_CHOSEN(zephyr_display), width) == WIDTH);
BUILD_ASSERT(DT_PROP(DT_CHOSEN(zephyr_display), height) == SCREEN_ROWS * GLYPH_HEIGHT);

static const struct device *const display = DEVICE_DT_GET(DT_CHOSEN(zephyr_display));
static const struct device *const engine = DEVICE_DT_GET_ONE(pano_g1_dma);

static struct screen screen;
static screen_cell shown[SCREEN_ROWS][SCREEN_COLUMNS];
static uint32_t rows_with_cursor;       /* as drawn */
static uint8_t *picture;
static uint8_t glyphs[NUM_CHARS][GLYPH_HEIGHT];
static bool panicking;

RING_BUF_DECLARE(text, CONFIG_PANO_TERMINAL_BUFFER_SIZE);
static struct k_spinlock text_lock;
static K_SEM_DEFINE(text_ready, 0, 1);

/* The 16 usual colours */
static const uint32_t palette[16] = {
	0x000000, 0xAA0000, 0x00AA00, 0xAA5500, 0x0000AA, 0xAA00AA, 0x00AAAA, 0xAAAAAA,
	0x555555, 0xFF5555, 0x55FF55, 0xFFFF55, 0x5555FF, 0xFF55FF, 0x55FFFF, 0xFFFFFF,
};

/* Zephyr's font of 10x16 has characters of at most 8 columns, most of them in columns 2 to 9. Turns the columns
 * of bits into rows, with the leftmost pixel in bit 0.
 */
static bool load_font(void)
{
	STRUCT_SECTION_FOREACH(cfb_font, font) {
		if (font->width != 10 || font->height != GLYPH_HEIGHT || font->first_char > FIRST_CHAR ||
		    font->last_char < FIRST_CHAR + NUM_CHARS - 1) {
			continue;
		}
		for (int c = 0; c < NUM_CHARS; c++) {
			const uint8_t *data = (const uint8_t *)font->data + (c + FIRST_CHAR - font->first_char) * 20;
			int first = 0;

			while (first < 2 && data[2 * first] == 0 && data[2 * first + 1] == 0) {
				first++;
			}
			for (int x = 0; x < GLYPH_WIDTH; x++) {
				uint32_t column = data[2 * (first + x)] | data[2 * (first + x) + 1] << 8;

				for (int y = 0; y < GLYPH_HEIGHT; y++) {
					glyphs[c][y] |= (column >> y & 1) << x;
				}
			}
		}
		/* A dot, because the zero of this font looks just like the letter O. */
		glyphs['0' - FIRST_CHAR][7] |= 0x18;
		glyphs['0' - FIRST_CHAR][8] |= 0x18;
		return true;
	}
	return false;
}

/* Four pixels for each combination of four bits */
static const uint32_t masks[16] = {
	0x00000000, 0x000000FF, 0x0000FF00, 0x0000FFFF, 0x00FF0000, 0x00FF00FF, 0x00FFFF00, 0x00FFFFFF,
	0xFF000000, 0xFF0000FF, 0xFF00FF00, 0xFF00FFFF, 0xFFFF0000, 0xFFFF00FF, 0xFFFFFF00, 0xFFFFFFFF,
};

static void draw(int row, int column, screen_cell cell)
{
	uint32_t *to = (uint32_t *)(picture + row * ROW_BYTES + column * GLYPH_WIDTH);
	uint32_t c = (cell & 0xFF) - FIRST_CHAR;
	uint32_t background = (cell >> 12) * 0x01010101;
	uint32_t change = background ^ (cell >> 8 & 15) * 0x01010101;
	const uint8_t *glyph = glyphs[c < NUM_CHARS ? c : '?' - FIRST_CHAR];

	for (int y = 0; y < GLYPH_HEIGHT; y++, to += WIDTH / 4) {
		to[0] = background ^ (masks[glyph[y] & 15] & change);
		to[1] = background ^ (masks[glyph[y] >> 4] & change);
	}
}

/* One row of text at a time, 0.1 ms each, so that received frames can be fetched in between. */
static void scroll_picture(int rows)
{
	for (int row = 0; row < SCREEN_ROWS - rows; row++) {
		struct pano_dma_job job = {
			.src = (uintptr_t)picture + (row + rows) * ROW_BYTES,
			.dst = (uintptr_t)picture + row * ROW_BYTES,
			.width = ROW_BYTES,
			.rows = 1,
			.flags = PANO_DMA_COPY,
		};

		if (!panicking) {
			pano_dma_lock(engine);
		}
		pano_dma_run(engine, &job);
		if (!panicking) {
			pano_dma_unlock(engine);
		}
	}
	memmove(shown[0], shown[rows], (SCREEN_ROWS - rows) * sizeof(shown[0]));
}

static void update(void)
{
	uint32_t changed = screen.changed | rows_with_cursor;
	int cursor_column = MIN(screen.column, SCREEN_COLUMNS - 1);

	if (screen.scrolled != 0) {
		if (screen.scrolled < SCREEN_ROWS) {
			scroll_picture(screen.scrolled);
		}
		changed = BIT_MASK(SCREEN_ROWS);
	}
	screen.scrolled = 0;
	screen.changed = 0;
	rows_with_cursor = screen.cursor ? BIT(screen.row) : 0;
	changed |= rows_with_cursor;

	for (int row = 0; row < SCREEN_ROWS; row++) {
		if ((changed & BIT(row)) == 0) {
			continue;
		}
		const screen_cell *cells = screen_row(&screen, row);

		for (int column = 0; column < SCREEN_COLUMNS; column++) {
			screen_cell cell = cells[column];

			if (screen.cursor && row == screen.row && column == cursor_column) {
				cell = (cell & 0xFF) | (cell >> 4 & 0xF00) | (cell << 4 & 0xF000);
			}
			if (cell != shown[row][column]) {
				shown[row][column] = cell;
				draw(row, column, cell);
			}
		}
	}
}

/* Returns whether there was any text. */
static bool take_text(void)
{
	uint8_t part[64];
	uint32_t size, total = 0;

	do {
		k_spinlock_key_t key = k_spin_lock(&text_lock);

		size = ring_buf_get(&text, part, sizeof(part));
		k_spin_unlock(&text_lock, key);
		for (uint32_t i = 0; i < size; i++) {
			screen_put(&screen, part[i]);
		}
		total += size;
	} while (size != 0 && total < TEXT_MAX);
	return total != 0;
}

size_t pano_terminal_write(const uint8_t *data, size_t size)
{
	k_spinlock_key_t key = k_spin_lock(&text_lock);

	size = ring_buf_put(&text, data, size);
	k_spin_unlock(&text_lock, key);
	k_sem_give(&text_ready);
	return size;
}

/* The console */

static printk_hook_fn_t next_hook;

static int put_console(int c)
{
	uint8_t byte = (uint8_t)c;

	(void)pano_terminal_write(&byte, 1);
	return next_hook != NULL ? next_hook(c) : c;
}

/* The log */

#ifdef CONFIG_LOG
static uint8_t log_line[128];

static int put_log(uint8_t *data, size_t size, void *context)
{
	ARG_UNUSED(context);
	(void)pano_terminal_write(data, size);
	return (int)size;
}

LOG_OUTPUT_DEFINE(log_output_terminal, put_log, log_line, sizeof(log_line));

static void terminal_log_process(const struct log_backend *const backend, union log_msg_generic *msg)
{
	ARG_UNUSED(backend);
	log_format_func_t_get(LOG_OUTPUT_TEXT)(&log_output_terminal, &msg->log, log_backend_std_get_flags());
}

static void terminal_log_dropped(const struct log_backend *const backend, uint32_t count)
{
	ARG_UNUSED(backend);
	log_backend_std_dropped(&log_output_terminal, count);
}

/* No other thread will run again, so what is printed before the end has to be drawn here. */
static void terminal_log_panic(const struct log_backend *const backend)
{
	ARG_UNUSED(backend);
	panicking = true;
	log_backend_std_panic(&log_output_terminal);
	while (picture != NULL && take_text()) {
		update();
	}
}

static const struct log_backend_api log_terminal_api = {
	.process = terminal_log_process,
	.dropped = IS_ENABLED(CONFIG_LOG_MODE_IMMEDIATE) ? NULL : terminal_log_dropped,
	.panic = terminal_log_panic,
};

LOG_BACKEND_DEFINE(log_backend_terminal, log_terminal_api, true);
#endif

static void terminal_thread(void *a, void *b, void *c)
{
	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);
	for (;;) {
		(void)k_sem_take(&text_ready, K_FOREVER);
		while (take_text()) {
			update();
			k_msleep(CONFIG_PANO_TERMINAL_PAUSE_MS);
		}
	}
}

static K_KERNEL_STACK_DEFINE(stack, 1024);
static struct k_thread thread;

static int terminal_init(void)
{
	if (!device_is_ready(display) || !device_is_ready(engine) || !load_font()) {
		return -ENODEV;
	}
	picture = display_get_framebuffer(display);
	(void)pano_display_set_palette(display, 0, palette, ARRAY_SIZE(palette));
	screen_init(&screen);
	update();
	(void)display_blanking_off(display);

	next_hook = __printk_get_hook();
	__printk_hook_install(put_console);
	__stdout_hook_install(put_console);

	k_thread_create(&thread, stack, K_KERNEL_STACK_SIZEOF(stack), terminal_thread, NULL, NULL, NULL,
			CONFIG_PANO_TERMINAL_PRIORITY, 0, K_NO_WAIT);
	k_thread_name_set(&thread, "terminal");
	return 0;
}

SYS_INIT(terminal_init, APPLICATION, 0);
