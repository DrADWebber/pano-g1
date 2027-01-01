/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * What a USB keyboard and two gamepads are to each machine. Letters and digits are where they were. For other signs, the
 * key that has the sign on a keyboard for the USA gives it, also if the machine has it on another key.
 */

#include "keymap.h"

#include <stdbool.h>
#include <string.h>

/* USB's numbers of keys */
#define KEY_A         0x04
#define KEY_1         0x1E
#define KEY_ENTER     0x28
#define KEY_ESCAPE    0x29
#define KEY_BACKSPACE 0x2A
#define KEY_TAB       0x2B
#define KEY_SPACE     0x2C
#define KEY_MINUS     0x2D
#define KEY_SLASH     0x38
#define KEY_CAPS_LOCK 0x39
#define KEY_F(n)      (0x39 + (n))
#define KEY_INSERT    0x49
#define KEY_HOME      0x4A
#define KEY_PAGE_UP   0x4B
#define KEY_DELETE    0x4C
#define KEY_RIGHT     0x4F
#define KEY_LEFT      0x50
#define KEY_DOWN      0x51
#define KEY_UP        0x52
#define KEY_PAD_ENTER 0x58
#define KEY_PAD(n)    ((n) == 0 ? 0x62 : 0x58 + (n))
#define KEY_CTRL      0xE0
#define KEY_SHIFT     0xE1
#define KEY_RIGHT_CTRL  0xE4
#define KEY_RIGHT_SHIFT 0xE5
#define KEY_RIGHT_ALT   0xE6

#define NO_SIGN '\1'

/* What the keys from KEY_1 to KEY_SLASH say, without and with shift */
static const char signs[] = "1234567890\1\1\1\1 -=[]\\\\;'`,./";
/* The C64 has an arrow in place of the _. */
static const char shifted_signs[] = "!@#$%^&*()\1\1\1\1 _+{}||:\"~<>?";

static bool held(const struct pano_input *input, uint8_t key)
{
	return pano_input_key(input, key);
}

/* Several keys do the same. */
struct button {
	uint8_t keys[5];
	uint16_t pad;                   /* or any of these on a gamepad */
	uint8_t bit;
};

static uint8_t from_keys(const struct pano_input *input, const struct button *buttons, size_t count)
{
	uint8_t bits = 0;

	for (size_t i = 0; i < count; i++) {
		for (size_t j = 0; j < sizeof(buttons[i].keys); j++) {
			if (buttons[i].keys[j] != 0 && held(input, buttons[i].keys[j])) {
				bits |= buttons[i].bit;
			}
		}
	}
	return bits;
}

static uint8_t from_pad(uint16_t pad, const struct button *buttons, size_t count)
{
	uint8_t bits = 0;

	for (size_t i = 0; i < count; i++) {
		bits |= (pad & buttons[i].pad) != 0 ? buttons[i].bit : 0;
	}
	return bits;
}

/* The keyboard and the first gamepad are player 1. */
static uint16_t two_players(const struct pano_input *input, const struct button *buttons, size_t count)
{
	return (uint16_t)(from_keys(input, buttons, count) | from_pad(input->pads[0], buttons, count) |
			  from_pad(input->pads[1], buttons, count) << 8);
}

#define COUNT(array) (sizeof(array) / sizeof((array)[0]))

static const struct button lynx_buttons[] = {
	{{KEY_UP}, PANO_PAD_UP, PANO_LYNX_UP},
	{{KEY_DOWN}, PANO_PAD_DOWN, PANO_LYNX_DOWN},
	{{KEY_LEFT}, PANO_PAD_LEFT, PANO_LYNX_LEFT},
	{{KEY_RIGHT}, PANO_PAD_RIGHT, PANO_LYNX_RIGHT},
	{{KEY_A + 'x' - 'a', KEY_SPACE}, PANO_PAD_A | PANO_PAD_Y, PANO_LYNX_A},
	{{KEY_A + 'z' - 'a'}, PANO_PAD_B | PANO_PAD_X, PANO_LYNX_B},
	{{KEY_1}, PANO_PAD_L, PANO_LYNX_OPTION_1},
	{{KEY_1 + 1}, PANO_PAD_R, PANO_LYNX_OPTION_2},
};

static const struct button nes_buttons[] = {
	{{KEY_UP, KEY_PAD(8)}, PANO_PAD_UP, PANO_NES_UP},
	{{KEY_DOWN, KEY_PAD(2)}, PANO_PAD_DOWN, PANO_NES_DOWN},
	{{KEY_LEFT, KEY_PAD(4)}, PANO_PAD_LEFT, PANO_NES_LEFT},
	{{KEY_RIGHT, KEY_PAD(6)}, PANO_PAD_RIGHT, PANO_NES_RIGHT},
	{{KEY_A + 'x' - 'a', KEY_SPACE, KEY_RIGHT_ALT, KEY_PAD(0), KEY_PAD(5)}, PANO_PAD_A | PANO_PAD_Y, PANO_NES_A},
	{{KEY_A + 'z' - 'a', KEY_RIGHT_CTRL}, PANO_PAD_B | PANO_PAD_X, PANO_NES_B},
	{{KEY_ENTER, KEY_PAD_ENTER}, PANO_PAD_START, PANO_NES_START},
	{{KEY_RIGHT_SHIFT, KEY_TAB}, PANO_PAD_SELECT, PANO_NES_SELECT},
};

static const struct button sms_buttons[] = {
	{{KEY_UP, KEY_PAD(8)}, PANO_PAD_UP, PANO_SMS_UP},
	{{KEY_DOWN, KEY_PAD(2)}, PANO_PAD_DOWN, PANO_SMS_DOWN},
	{{KEY_LEFT, KEY_PAD(4)}, PANO_PAD_LEFT, PANO_SMS_LEFT},
	{{KEY_RIGHT, KEY_PAD(6)}, PANO_PAD_RIGHT, PANO_SMS_RIGHT},
	{{KEY_A + 'z' - 'a', KEY_SPACE, KEY_PAD(0), KEY_PAD(5)}, PANO_PAD_A | PANO_PAD_X, PANO_SMS_1},
	{{KEY_A + 'x' - 'a', KEY_RIGHT_ALT}, PANO_PAD_B | PANO_PAD_Y, PANO_SMS_2},
};

/* The digits on the right side of the keyboard are a joystick. */
#define JOYSTICK(up, down, left, right, fire)                                                                                \
	{{KEY_PAD(7), KEY_PAD(8), KEY_PAD(9)}, PANO_PAD_UP, up},                                                             \
	{{KEY_PAD(1), KEY_PAD(2), KEY_PAD(3)}, PANO_PAD_DOWN, down},                                                         \
	{{KEY_PAD(1), KEY_PAD(4), KEY_PAD(7)}, PANO_PAD_LEFT, left},                                                         \
	{{KEY_PAD(3), KEY_PAD(6), KEY_PAD(9)}, PANO_PAD_RIGHT, right},                                                       \
	{{KEY_PAD(0), KEY_PAD(5)}, PANO_PAD_A | PANO_PAD_B | PANO_PAD_X | PANO_PAD_Y, fire}

static const struct button c64_joystick[] = {
	JOYSTICK(PANO_C64_UP, PANO_C64_DOWN, PANO_C64_LEFT, PANO_C64_RIGHT, PANO_C64_FIRE),
};

static const struct button zx_joystick[] = {
	JOYSTICK(PANO_ZX_UP, PANO_ZX_DOWN, PANO_ZX_LEFT, PANO_ZX_RIGHT, PANO_ZX_FIRE),
};

struct special {
	uint8_t key;
	uint64_t keys;
};

static uint64_t from_specials(const struct pano_input *input, const struct special *specials, size_t count)
{
	uint64_t keys = 0;

	for (size_t i = 0; i < count; i++) {
		keys |= held(input, specials[i].key) ? specials[i].keys : 0;
	}
	return keys;
}

/* Finds a sign in a table with "width" keys in each row. Returns the key's bit, or 0. */
static uint64_t find(const char *table, size_t width, char sign)
{
	const char *found = sign != NO_SIGN ? strchr(table, sign) : NULL;
	size_t place;

	if (found == NULL) {
		return 0;
	}
	place = (size_t)(found - table);
	return 1ULL << (place / width * 8 + place % width);
}

/* The C64's keys by column and row. ` is the arrow to the left, ^ the arrow up, and \ the pound. */
static const char c64_signs[] = "\1\1\1\1\1\1\1\1"
				"3wa4zse\1"
				"5rd6cftx"
				"7yg8bhuv"
				"9ij0mkon"
				"+pl-.:@,"
				"\\*;\1\1=^/"
				"1`\1" "2 \1q\1";
static const char c64_shifted[] = "\1\1\1\1\1\1\1\1"
				  "#\1\1$\1\1\1\1"
				  "%\1\1&\1\1\1\1"
				  "'\1\1(\1\1\1\1"
				  ")\1\1\1\1\1\1\1"
				  "\1\1\1\1>[\1<"
				  "\1\1]\1\1\1\1?"
				  "!\1\1\"\1\1\1\1";

#define C64_SHIFT       PANO_C64_KEY(1, 7)
#define C64_RIGHT_SHIFT PANO_C64_KEY(6, 4)
#define C64_RIGHT       PANO_C64_KEY(0, 2)
#define C64_DOWN        PANO_C64_KEY(0, 7)
#define C64_F1          PANO_C64_KEY(0, 4)
#define C64_F3          PANO_C64_KEY(0, 5)
#define C64_F5          PANO_C64_KEY(0, 6)
#define C64_F7          PANO_C64_KEY(0, 3)

static struct machine_keys c64_keys(const struct pano_input *input)
{
	static const struct special specials[] = {
		{KEY_ENTER, PANO_C64_KEY(0, 1)},
		{KEY_PAD_ENTER, PANO_C64_KEY(0, 1)},
		{KEY_ESCAPE, PANO_C64_KEY(7, 7)},       /* RUN/STOP */
		{KEY_BACKSPACE, PANO_C64_KEY(0, 0)},    /* DEL */
		{KEY_DELETE, PANO_C64_KEY(0, 0)},
		{KEY_INSERT, PANO_C64_KEY(0, 0) | C64_SHIFT},
		{KEY_HOME, PANO_C64_KEY(6, 3)},
		{KEY_TAB, PANO_C64_KEY(7, 2)},          /* CTRL */
		{KEY_CTRL, PANO_C64_KEY(7, 5)},         /* the Commodore key */
		{KEY_RIGHT_CTRL, PANO_C64_KEY(7, 5)},
		{KEY_RIGHT, C64_RIGHT},
		{KEY_LEFT, C64_RIGHT | C64_SHIFT},
		{KEY_DOWN, C64_DOWN},
		{KEY_UP, C64_DOWN | C64_SHIFT},
		{KEY_F(1), C64_F1},
		{KEY_F(2), C64_F1 | C64_SHIFT},
		{KEY_F(3), C64_F3},
		{KEY_F(4), C64_F3 | C64_SHIFT},
		{KEY_F(5), C64_F5},
		{KEY_F(6), C64_F5 | C64_SHIFT},
		{KEY_F(7), C64_F7},
		{KEY_F(8), C64_F7 | C64_SHIFT},
	};
	bool shift = held(input, KEY_SHIFT), right_shift = held(input, KEY_RIGHT_SHIFT), any_shift = shift || right_shift;
	struct machine_keys to = {.keys = from_specials(input, specials, COUNT(specials))};

	for (int i = 0; i < 26; i++) {
		to.keys |= held(input, (uint8_t)(KEY_A + i)) ? find(c64_signs, 8, (char)('a' + i)) : 0;
	}
	for (uint8_t key = KEY_1; key <= KEY_SLASH; key++) {
		char sign = any_shift ? shifted_signs[key - KEY_1] : signs[key - KEY_1];
		uint64_t plain, with_shift;

		if (!held(input, key) || sign == NO_SIGN) {
			continue;
		}
		plain = find(c64_signs, 8, sign == '_' ? '`' : sign);
		with_shift = find(c64_shifted, 8, sign);
		to.keys |= plain | with_shift;
		if (sign != ' ' && plain != 0) {
			shift = false;                  /* it has the sign without shift */
			right_shift = false;
		} else if (with_shift != 0) {
			shift = true;
		}
	}
	to.keys |= (shift ? C64_SHIFT : 0) | (right_shift ? C64_RIGHT_SHIFT : 0);

	/* Most games use joystick 2. */
	to.input = (uint16_t)(PANO_C64_JOYSTICK_2(from_keys(input, c64_joystick, COUNT(c64_joystick)) |
						  from_pad(input->pads[0], c64_joystick, COUNT(c64_joystick))) |
			      PANO_C64_JOYSTICK_1(from_pad(input->pads[1], c64_joystick, COUNT(c64_joystick))) |
			      (held(input, KEY_PAGE_UP) ? PANO_C64_RESTORE : 0));
	/* To start games without a keyboard */
	to.keys |= (input->pads[0] & PANO_PAD_START) != 0 ? C64_F1 : 0;
	to.keys |= (input->pads[0] & PANO_PAD_SELECT) != 0 ? PANO_C64_KEY(7, 4) : 0;
	return to;
}

/* The Spectrum's keys by row, 5 in each, and what they give with Symbol Shift */
static const char zx_signs[] = "\1zxcv"
			       "asdfg"
			       "qwert"
			       "12345"
			       "09876"
			       "poiuy"
			       "\1lkjh"
			       " \1mnb";
static const char zx_symbols[] = "\1:\1?/"
				 "\1\1\1\1\1"
				 "\1\1\1<>"
				 "!@#$%"
				 "_)('&"
				 "\";\1\1\1"
				 "\1=+-^"
				 "\1\1.,*";

static struct machine_keys zx_keys(const struct pano_input *input)
{
	static const struct special specials[] = {
		{KEY_ENTER, PANO_ZX_ENTER},
		{KEY_PAD_ENTER, PANO_ZX_ENTER},
		{KEY_CTRL, PANO_ZX_SYMBOL_SHIFT},
		{KEY_RIGHT_CTRL, PANO_ZX_SYMBOL_SHIFT},
		{KEY_BACKSPACE, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(4, 0)},
		{KEY_ESCAPE, PANO_ZX_CAPS_SHIFT | PANO_ZX_SPACE},       /* BREAK */
		{KEY_CAPS_LOCK, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(3, 1)},
		{KEY_TAB, PANO_ZX_CAPS_SHIFT | PANO_ZX_SYMBOL_SHIFT},   /* extended mode */
		{KEY_LEFT, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(3, 4)},
		{KEY_DOWN, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(4, 4)},
		{KEY_UP, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(4, 3)},
		{KEY_RIGHT, PANO_ZX_CAPS_SHIFT | PANO_ZX_KEY(4, 2)},
	};
	/* The second joystick is a Sinclair one, which presses keys. */
	static const struct {
		uint16_t pad;
		uint64_t key;
	} second[] = {
		{PANO_PAD_LEFT, PANO_ZX_KEY(4, 4)},
		{PANO_PAD_RIGHT, PANO_ZX_KEY(4, 3)},
		{PANO_PAD_DOWN, PANO_ZX_KEY(4, 2)},
		{PANO_PAD_UP, PANO_ZX_KEY(4, 1)},
		{PANO_PAD_A | PANO_PAD_B | PANO_PAD_X | PANO_PAD_Y, PANO_ZX_KEY(4, 0)},
	};
	bool shift = held(input, KEY_SHIFT) || held(input, KEY_RIGHT_SHIFT), caps = shift;
	struct machine_keys to = {.keys = from_specials(input, specials, COUNT(specials))};

	for (int i = 0; i < 26; i++) {
		to.keys |= held(input, (uint8_t)(KEY_A + i)) ? find(zx_signs, 5, (char)('a' + i)) : 0;
	}
	for (uint8_t key = KEY_1; key <= KEY_SLASH; key++) {
		uint64_t plain = find(zx_signs, 5, signs[key - KEY_1]), symbol;

		if (!held(input, key)) {
			continue;
		}
		if (plain != 0) {
			to.keys |= plain;               /* a digit or the space */
			continue;
		}
		symbol = find(zx_symbols, 5, shift ? shifted_signs[key - KEY_1] : signs[key - KEY_1]);
		if (symbol != 0) {
			to.keys |= symbol | PANO_ZX_SYMBOL_SHIFT;
			caps = false;
		}
	}
	to.keys |= caps ? PANO_ZX_CAPS_SHIFT : 0;
	to.input = (uint16_t)(from_keys(input, zx_joystick, COUNT(zx_joystick)) |
			      from_pad(input->pads[0], zx_joystick, COUNT(zx_joystick)));
	for (size_t i = 0; i < COUNT(second); i++) {
		to.keys |= (input->pads[1] & second[i].pad) != 0 ? second[i].key : 0;
	}
	to.keys |= (input->pads[0] & PANO_PAD_START) != 0 ? PANO_ZX_ENTER : 0;
	to.keys |= (input->pads[0] & PANO_PAD_SELECT) != 0 ? PANO_ZX_SPACE : 0;
	return to;
}

struct machine_keys keymap(enum pano_machine machine, const struct pano_input *input)
{
	struct machine_keys to = {0};

	switch (machine) {
	case PANO_MACHINE_LYNX:
		to.input = (uint16_t)(from_keys(input, lynx_buttons, COUNT(lynx_buttons)) |
				      from_pad(input->pads[0], lynx_buttons, COUNT(lynx_buttons)) |
				      (held(input, KEY_ENTER) || (input->pads[0] & PANO_PAD_START) != 0 ? PANO_LYNX_PAUSE : 0));
		break;
	case PANO_MACHINE_C64:
		to = c64_keys(input);
		break;
	case PANO_MACHINE_NES:
		to.input = two_players(input, nes_buttons, COUNT(nes_buttons));
		break;
	case PANO_MACHINE_SMS:
		to.input = two_players(input, sms_buttons, COUNT(sms_buttons));
		to.input |= held(input, KEY_ENTER) || held(input, KEY_PAD_ENTER) ||
			    ((input->pads[0] | input->pads[1]) & PANO_PAD_START) != 0 ? PANO_SMS_PAUSE : 0;
		to.input |= held(input, KEY_F(2)) ? PANO_SMS_RESET : 0;
		break;
	case PANO_MACHINE_ZX:
		to = zx_keys(input);
		break;
	default:
		break;
	}
	return to;
}
