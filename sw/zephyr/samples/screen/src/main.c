/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Draws colour bars, all 256 colours and some text on the monitor. The pixels are RRRGGGBB.
 */

#include <pano/display.h>
#include <string.h>
#include <zephyr/display/cfb.h>
#include <zephyr/drivers/display.h>
#include <zephyr/kernel.h>

#define WIDTH  640
#define HEIGHT 480

static const struct device *const display = DEVICE_DT_GET(DT_CHOSEN(zephyr_display));
static uint8_t *picture;

static void box(int x, int y, int width, int height, uint8_t colour)
{
	for (int row = y; row < y + height; row++) {
		memset(picture + row * WIDTH + x, colour, width);
	}
}

/* Zephyr's fonts hold columns of bits, with the top pixel in the lowest bit or the highest. */
static void text(const struct cfb_font *font, int x, int y, const char *s, uint8_t colour)
{
	size_t column = DIV_ROUND_UP(font->height, 8);

	for (; *s != 0; s++, x += font->width) {
		const uint8_t *glyph = (const uint8_t *)font->data +
				       (*s - font->first_char) * font->width * column;

		for (int i = 0; i < font->width; i++) {
			for (int j = 0; j < font->height; j++) {
				int bit = (font->caps & CFB_FONT_MSB_FIRST) ? 7 - j % 8 : j % 8;

				if (glyph[i * column + j / 8] & BIT(bit)) {
					picture[(y + j) * WIDTH + x + i] = colour;
				}
			}
		}
	}
}

int main(void)
{
	static const uint8_t bars[] = {0xFF, 0xFC, 0x1F, 0x1C, 0xE3, 0xE0, 0x03, 0x00};
	const struct cfb_font *large = NULL;
	uint32_t palette[256];

	if (!device_is_ready(display)) {
		printk("no display\n");
		return 0;
	}
	picture = display_get_framebuffer(display);
	for (uint32_t i = 0; i < ARRAY_SIZE(palette); i++) {
		palette[i] = (i >> 5) * 255 / 7 << 16 | (i >> 2 & 7) * 255 / 7 << 8 | (i & 3) * 255 / 3;
	}
	pano_display_set_palette(display, 0, palette, ARRAY_SIZE(palette));

	for (int i = 0; i < 8; i++) {
		box(i * WIDTH / 8, 0, WIDTH / 8, 200, bars[i]);
	}
	for (int i = 0; i < 256; i++) {
		box(64 + i % 32 * 16, 220 + i / 32 * 16, 16, 16, i);
	}
	STRUCT_SECTION_FOREACH(cfb_font, font) {
		if (large == NULL || font->height > large->height) {
			large = font;
		}
	}
	text(large, 64, 370, "Pano G1 running Zephyr", 0xFF);
	/* A frame around everything shows whether the edges are right. */
	box(0, 0, WIDTH, 1, 0xE0);
	box(0, HEIGHT - 1, WIDTH, 1, 0xE0);
	box(0, 0, 1, HEIGHT, 0xE0);
	box(WIDTH - 1, 0, 1, HEIGHT, 0xE0);

	display_blanking_off(display);
	pano_display_show(display, NULL);
	/* That frame has ended, so the picture starts now. */
	k_msleep(34);
	printk("drawn\n");
	return 0;
}
