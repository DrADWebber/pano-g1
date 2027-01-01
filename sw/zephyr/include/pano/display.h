/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * What the Pano G1's display can do beyond Zephyr's display interface.
 */

#ifndef PANO_DISPLAY_H_
#define PANO_DISPLAY_H_

#include <stddef.h>
#include <stdint.h>
#include <zephyr/device.h>

/* A picture for pano_display_show() must start at a multiple of this. */
#define PANO_DISPLAY_ALIGN 128

/* Sets colours, as 0xRRGGBB, from the given pixel value on. At first the palette is grey, from black to
 * white. Changes are visible at once.
 */
int pano_display_set_palette(const struct device *dev, uint8_t first, const uint32_t *colours, size_t count);

/* Shows another picture of 640x480 bytes from the next frame on, and waits until then. NULL is the
 * driver's own one, which display_write() and display_get_framebuffer() use.
 */
int pano_display_show(const struct device *dev, const uint8_t *picture);

/* What pano_display_set_mode() can combine. Lines of such a picture start every 1024 bytes. */
#define PANO_DISPLAY_TWICE      1               /* enlarged */
#define PANO_DISPLAY_FOUR_TIMES 2
#define PANO_DISPLAY_RGB444     4               /* pixels of 16 bits, 0x0RGB */
#define PANO_DISPLAY_MACHINE    8               /* the picture of the emulated machine */
#define PANO_DISPLAY_BORDER(n)  ((n) << 8)      /* black lines at the top, and as many at the bottom */

/* From the next frame on. 0 is the normal picture of 640x480 bytes. */
void pano_display_set_mode(const struct device *dev, uint32_t mode);

#endif
