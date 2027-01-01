/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Driver for the display output (rtl/soc/apb_disp.sv). The picture has one byte per pixel. Zephyr has no
 * format for a palette of 256 colours, so it is called greyscale, which is what the palette starts as.
 */

#define DT_DRV_COMPAT pano_g1_display

#include <errno.h>
#include <string.h>
#include <pano/display.h>
#include <zephyr/drivers/display.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/sys_io.h>

#define CTRL    0x000
#define BASE    0x004
#define STATUS  0x008
#define MODE    0x00C
#define PALETTE 0x400

#define CTRL_EN      BIT(0)
#define STATUS_ENDED BIT(0)

#define FRAME_MS 17

struct display_pano_config {
	mem_addr_t regs;
	uint8_t *picture;
	uint16_t width;
	uint16_t height;
};

/* The memory must have the data before the display reads it. */
static void finish_writes(void)
{
	__asm__ volatile("fence" ::: "memory");
}

static bool fits(const struct display_pano_config *config, uint16_t x, uint16_t y,
		 const struct display_buffer_descriptor *desc)
{
	return x + desc->width <= config->width && y + desc->height <= config->height &&
	       desc->pitch >= desc->width && desc->buf_size >= (size_t)desc->pitch * desc->height;
}

static int display_pano_write(const struct device *dev, const uint16_t x, const uint16_t y,
			      const struct display_buffer_descriptor *desc, const void *buf)
{
	const struct display_pano_config *config = dev->config;
	const uint8_t *from = buf;

	if (!fits(config, x, y, desc)) {
		return -EINVAL;
	}
	for (size_t row = 0; row < desc->height; row++) {
		memcpy(config->picture + (y + row) * config->width + x, from + row * desc->pitch, desc->width);
	}
	finish_writes();
	return 0;
}

static int display_pano_read(const struct device *dev, const uint16_t x, const uint16_t y,
			     const struct display_buffer_descriptor *desc, void *buf)
{
	const struct display_pano_config *config = dev->config;
	uint8_t *to = buf;

	if (!fits(config, x, y, desc)) {
		return -EINVAL;
	}
	for (size_t row = 0; row < desc->height; row++) {
		memcpy(to + row * desc->pitch, config->picture + (y + row) * config->width + x, desc->width);
	}
	return 0;
}

static void *display_pano_get_framebuffer(const struct device *dev)
{
	const struct display_pano_config *config = dev->config;

	return config->picture;
}

static int display_pano_blanking_on(const struct device *dev)
{
	const struct display_pano_config *config = dev->config;

	sys_write32(0, config->regs + CTRL);
	return 0;
}

static int display_pano_blanking_off(const struct device *dev)
{
	const struct display_pano_config *config = dev->config;

	sys_write32(CTRL_EN, config->regs + CTRL);
	return 0;
}

static void display_pano_get_capabilities(const struct device *dev, struct display_capabilities *caps)
{
	const struct display_pano_config *config = dev->config;

	*caps = (struct display_capabilities){
		.x_resolution = config->width,
		.y_resolution = config->height,
		.supported_pixel_formats = PIXEL_FORMAT_L_8,
		.current_pixel_format = PIXEL_FORMAT_L_8,
		.current_orientation = DISPLAY_ORIENTATION_NORMAL,
	};
}

static int display_pano_set_pixel_format(const struct device *dev, const enum display_pixel_format format)
{
	ARG_UNUSED(dev);
	return format == PIXEL_FORMAT_L_8 ? 0 : -ENOTSUP;
}

int pano_display_set_palette(const struct device *dev, uint8_t first, const uint32_t *colours, size_t count)
{
	const struct display_pano_config *config = dev->config;

	if (first + count > 256) {
		return -EINVAL;
	}
	for (size_t i = 0; i < count; i++) {
		sys_write32(colours[i], config->regs + PALETTE + 4 * (first + i));
	}
	return 0;
}

int pano_display_show(const struct device *dev, const uint8_t *picture)
{
	const struct display_pano_config *config = dev->config;

	if (picture == NULL) {
		picture = config->picture;
	}
	if (!IS_PTR_ALIGNED_BYTES(picture, PANO_DISPLAY_ALIGN)) {
		return -EINVAL;
	}
	finish_writes();
	sys_write32((uint32_t)(uintptr_t)picture, config->regs + BASE);
	/* If a frame ends between these two, this waits for one more than it has to. */
	sys_write32(STATUS_ENDED, config->regs + STATUS);
	for (int i = 0; !(sys_read32(config->regs + STATUS) & STATUS_ENDED); i++) {
		if (i > 3 * FRAME_MS) {
			return -EIO;
		}
		k_msleep(1);
	}
	return 0;
}

void pano_display_set_mode(const struct device *dev, uint32_t mode)
{
	const struct display_pano_config *config = dev->config;

	sys_write32(mode, config->regs + MODE);
}

static int display_pano_init(const struct device *dev)
{
	const struct display_pano_config *config = dev->config;

	for (uint32_t i = 0; i < 256; i++) {
		sys_write32(i * 0x010101, config->regs + PALETTE + 4 * i);
	}
	sys_write32((uint32_t)(uintptr_t)config->picture, config->regs + BASE);
	return 0;
}

static DEVICE_API(display, display_pano_api) = {
	.blanking_on = display_pano_blanking_on,
	.blanking_off = display_pano_blanking_off,
	.write = display_pano_write,
	.read = display_pano_read,
	.get_framebuffer = display_pano_get_framebuffer,
	.get_capabilities = display_pano_get_capabilities,
	.set_pixel_format = display_pano_set_pixel_format,
};

#define DISPLAY_PANO_DEFINE(n)                                                                     \
	static uint8_t picture_##n[DT_INST_PROP(n, width) * DT_INST_PROP(n, height)]               \
		__aligned(PANO_DISPLAY_ALIGN);                                                     \
	static const struct display_pano_config config_##n = {                                     \
		.regs = DT_INST_REG_ADDR(n),                                                       \
		.picture = picture_##n,                                                            \
		.width = DT_INST_PROP(n, width),                                                   \
		.height = DT_INST_PROP(n, height),                                                 \
	};                                                                                         \
	DEVICE_DT_INST_DEFINE(n, display_pano_init, NULL, NULL, &config_##n, POST_KERNEL,          \
			      CONFIG_DISPLAY_INIT_PRIORITY, &display_pano_api);

DT_INST_FOREACH_STATUS_OKAY(DISPLAY_PANO_DEFINE)
