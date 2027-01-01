/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * The machine in the FPGA, and the game that it plays
 */

#ifndef GAME_H_
#define GAME_H_

#include <pano/input.h>
#include <pano/machine.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct game_machine {
	const char *name;
	const char *folder;             /* on the memory stick, for games and for ROMs */
	const char *ends;               /* of the names of its files */
	const char *options[2];         /* what the user can choose, or NULL */
	uint32_t display;
};

/* NULL if the FPGA has no machine */
const struct game_machine *game_machine(void);

/* Which of the options is chosen */
extern bool game_option;

/* Starts a game. It is copied. Returns NULL, or what is wrong. */
const char *game_start(const char *name, const uint8_t *data, size_t size);

/* Plays until the user wants the menu: F12, or Select and Start on a gamepad. The machine then waits. */
void game_play(void);

/* Whether there is one that can go on */
bool game_is_there(void);

#endif /* GAME_H_ */
