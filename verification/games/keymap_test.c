/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * What a keyboard for the USA and gamepads are to each machine (sw/zephyr/games/src/keymap.c). The signs that somebody types
 * are looked up in pictures of the machines' own keyboards, which are drawn here as they are in the original manuals.
 */

#include <stdio.h>
#include <string.h>

#include "keymap.h"

static int tests, passed;

static void result(const char *what, bool good)
{
	tests++;
	passed += good;
	if (!good) {
		printf("FAIL keymap/%s: wrong keys\n", what);
	}
}

static void hold(struct pano_input *input, uint8_t key)
{
	input->keys[key / 32] |= 1U << (key % 32);
}

/* A keyboard for the USA: a USB number, and what the key gives */
static const struct {
	uint8_t key;
	char plain, shifted;
} pc[] = {
	{0x1E, '1', '!'}, {0x1F, '2', '@'}, {0x20, '3', '#'}, {0x21, '4', '$'}, {0x22, '5', '%'}, {0x23, '6', '^'},
	{0x24, '7', '&'}, {0x25, '8', '*'}, {0x26, '9', '('}, {0x27, '0', ')'}, {0x2C, ' ', ' '}, {0x2D, '-', '_'},
	{0x2E, '=', '+'}, {0x2F, '[', '{'}, {0x30, ']', '}'}, {0x33, ';', ':'}, {0x34, '\'', '"'}, {0x36, ',', '<'},
	{0x37, '.', '>'}, {0x38, '/', '?'},
};

/* The C64 by column (port A) and row (port B). # is a key without a sign, and the second sign is the one with shift. */
static const char *const c64[8][8] = {
	{"#", "#", "#", "#", "#", "#", "#", "#"},
	{"3#", "W", "A", "4$", "Z", "S", "E", "shift"},
	{"5%", "R", "D", "6&", "C", "F", "T", "X"},
	{"7'", "Y", "G", "8(", "B", "H", "U", "V"},
	{"9)", "I", "J", "0", "M", "K", "O", "N"},
	{"+", "P", "L", "-", ".>", ":[", "@", ",<"},
	{"pound", "*", ";]", "home", "shift", "=", "^", "/?"},
	{"1!", "_", "ctrl", "2\"", "  ", "cbm", "Q", "stop"},
};

/* The Spectrum by row, from the outer key to the inner one: the key, and what it gives with Symbol Shift */
static const char *const zx[8][5] = {
	{"caps", "Z:", "X", "C?", "V/"}, {"A", "S", "D", "F", "G"}, {"Q", "W", "E", "R<", "T>"}, {"1!", "2@", "3#", "4$", "5%"},
	{"0_", "9)", "8(", "7'", "6&"},  {"P\"", "O;", "I", "U", "Y"}, {"enter", "L=", "K+", "J-", "H^"}, {" ", "symbol", "M.", "N,", "B*"},
};

static bool c64_gives(char sign, uint64_t keys)
{
	bool shift = (keys & (PANO_C64_KEY(1, 7) | PANO_C64_KEY(6, 4))) != 0;
	int found = 0;

	for (int column = 0; column < 8; column++) {
		for (int row = 0; row < 8; row++) {
			const char *signs = c64[column][row];

			if ((keys & PANO_C64_KEY(column, row)) == 0 || strcmp(signs, "shift") == 0) {
				continue;
			}
			found += strlen(signs) <= 2 && signs[shift && signs[1] != '\0'] == sign && !(shift && signs[1] == '\0') ? 1 : 100;
		}
	}
	return found == 1;
}

static bool zx_gives(char sign, uint64_t keys)
{
	bool symbol = (keys & PANO_ZX_SYMBOL_SHIFT) != 0;
	int found = 0;

	for (int row = 0; row < 8; row++) {
		for (int key = 0; key < 5; key++) {
			const char *signs = zx[row][key];

			if ((keys & PANO_ZX_KEY(row, key)) == 0 || strcmp(signs, "symbol") == 0) {
				continue;
			}
			found += strlen(signs) <= 2 && signs[symbol] == sign ? 1 : 100;
		}
	}
	return found == 1;
}

static void typing(void)
{
	char name[60];

	for (int letter = 0; letter < 26; letter++) {
		struct pano_input input = {0};

		hold(&input, (uint8_t)(4 + letter));
		snprintf(name, sizeof(name), "%c", 'A' + letter);
		result(name, c64_gives((char)('A' + letter), keymap(PANO_MACHINE_C64, &input).keys) &&
				     zx_gives((char)('A' + letter), keymap(PANO_MACHINE_ZX, &input).keys));
		hold(&input, 0xE1);
		result("a letter with shift on the Spectrum", (keymap(PANO_MACHINE_ZX, &input).keys & PANO_ZX_CAPS_SHIFT) != 0);
		result("a letter with shift on the C64", (keymap(PANO_MACHINE_C64, &input).keys & PANO_C64_KEY(1, 7)) != 0);
	}
	for (size_t i = 0; i < sizeof(pc) / sizeof(pc[0]); i++) {
		for (int shift = 0; shift < 2; shift++) {
			struct pano_input input = {0};
			char sign = shift ? pc[i].shifted : pc[i].plain;

			hold(&input, pc[i].key);
			if (shift) {
				hold(&input, 0xE5);
			}
			snprintf(name, sizeof(name), "%c on the C64", sign);
			if (strchr("{}", sign) == NULL) {
				result(name, c64_gives(sign, keymap(PANO_MACHINE_C64, &input).keys));
			}
			/* Digits and the space keep the Spectrum's shift, which games use. It has no [ or ] that is so simple. */
			snprintf(name, sizeof(name), "%c on the Spectrum", sign);
			if (shift && (pc[i].key <= 0x27 || sign == ' ')) {
				result(name, keymap(PANO_MACHINE_ZX, &input).keys ==
						     (keymap(PANO_MACHINE_ZX, &(struct pano_input){{input.keys[0], input.keys[1]}, {0}}).keys |
						      PANO_ZX_CAPS_SHIFT));
			} else if (strchr("[]{}", sign) == NULL) {
				result(name, zx_gives(sign, keymap(PANO_MACHINE_ZX, &input).keys));
			}
		}
	}
}

static void pads(void)
{
	static const struct {
		enum pano_machine machine;
		uint16_t pad, first, second;
	} buttons[] = {
		{PANO_MACHINE_LYNX, PANO_PAD_UP | PANO_PAD_A, PANO_LYNX_UP | PANO_LYNX_A, 0},
		{PANO_MACHINE_LYNX, PANO_PAD_DOWN | PANO_PAD_START, PANO_LYNX_DOWN | PANO_LYNX_PAUSE, 0},
		{PANO_MACHINE_C64, PANO_PAD_LEFT | PANO_PAD_B, PANO_C64_JOYSTICK_2(PANO_C64_LEFT | PANO_C64_FIRE),
		 PANO_C64_JOYSTICK_1(PANO_C64_LEFT | PANO_C64_FIRE)},
		{PANO_MACHINE_NES, PANO_PAD_RIGHT | PANO_PAD_A | PANO_PAD_SELECT, PANO_NES_RIGHT | PANO_NES_A | PANO_NES_SELECT,
		 PANO_NES_CONTROLLER_2(PANO_NES_RIGHT | PANO_NES_A | PANO_NES_SELECT)},
		{PANO_MACHINE_SMS, PANO_PAD_DOWN | PANO_PAD_B, PANO_SMS_DOWN | PANO_SMS_2,
		 PANO_SMS_CONTROLLER_2(PANO_SMS_DOWN | PANO_SMS_2)},
		{PANO_MACHINE_SMS, PANO_PAD_START, PANO_SMS_PAUSE, PANO_SMS_PAUSE},
		{PANO_MACHINE_ZX, PANO_PAD_UP | PANO_PAD_X, PANO_ZX_UP | PANO_ZX_FIRE, 0},
	};

	for (size_t i = 0; i < sizeof(buttons) / sizeof(buttons[0]); i++) {
		struct pano_input input = {.pads = {buttons[i].pad, 0}};

		result("the first gamepad", keymap(buttons[i].machine, &input).input == buttons[i].first);
		input.pads[1] = buttons[i].pad;
		input.pads[0] = 0;
		result("the second gamepad", keymap(buttons[i].machine, &input).input == buttons[i].second);
	}
	/* A Sinclair joystick presses 6 to 0. */
	result("the second gamepad on the Spectrum",
	       keymap(PANO_MACHINE_ZX, &(struct pano_input){.pads = {0, PANO_PAD_UP | PANO_PAD_A}}).keys ==
		       (PANO_ZX_KEY(4, 1) | PANO_ZX_KEY(4, 0)));
}

int main(void)
{
	static const struct pano_input none;

	typing();
	pads();
	for (int machine = PANO_MACHINE_NONE; machine <= PANO_MACHINE_ZX; machine++) {
		struct machine_keys to = keymap((enum pano_machine)machine, &none);

		result("nothing held", to.keys == 0 && to.input == 0);
	}
	printf("RESULT %d of %d checks\n", passed, tests);
	return passed != tests;
}
