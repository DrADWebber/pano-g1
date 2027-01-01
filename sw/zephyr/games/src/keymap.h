/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * What a USB keyboard and two gamepads are to each machine.
 */

#ifndef KEYMAP_H_
#define KEYMAP_H_

#include <pano/input.h>
#include <pano/machine.h>

struct machine_keys {
	uint64_t keys;                  /* for pano_c64_set_keys() or pano_zx_set_keys() */
	uint16_t input;                 /* for pano_machine_set_input() */
};

struct machine_keys keymap(enum pano_machine machine, const struct pano_input *input);

#endif /* KEYMAP_H_ */
