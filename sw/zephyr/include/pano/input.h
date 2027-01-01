/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * USB keyboards and gamepads. All keyboards count as one. The first two gamepads are players 1 and 2; when one is
 * pulled out, the next that is plugged in takes its place.
 */

#ifndef PANO_INPUT_H_
#define PANO_INPUT_H_

#include <stdbool.h>
#include <stdint.h>
#include <zephyr/kernel.h>

#define PANO_PADS 2

/* The buttons of a gamepad by their place, as on an Xbox pad */
#define PANO_PAD_UP     0x0001          /* the cross, or the left stick */
#define PANO_PAD_DOWN   0x0002
#define PANO_PAD_LEFT   0x0004
#define PANO_PAD_RIGHT  0x0008
#define PANO_PAD_A      0x0010          /* below */
#define PANO_PAD_B      0x0020          /* right */
#define PANO_PAD_X      0x0040          /* left */
#define PANO_PAD_Y      0x0080          /* above */
#define PANO_PAD_L      0x0100
#define PANO_PAD_R      0x0200
#define PANO_PAD_SELECT 0x0400
#define PANO_PAD_START  0x0800

struct pano_input {
	uint32_t keys[8];               /* the keys that are held, a bit for each USB usage (HID usage page 7) */
	uint16_t pads[PANO_PADS];
};

static inline bool pano_input_key(const struct pano_input *input, uint8_t usage)
{
	return (input->keys[usage / 32] >> (usage % 32) & 1) != 0;
}

/* What is held now */
void pano_input_get(struct pano_input *input);

/* Waits for a change since the last call. Returns 0, or -EAGAIN if there was none. "input" is filled in both cases. */
int pano_input_wait(struct pano_input *input, k_timeout_t timeout);

#endif /* PANO_INPUT_H_ */
