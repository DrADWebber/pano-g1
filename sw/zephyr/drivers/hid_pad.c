/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Reports of USB gamepads. A device describes its reports itself (Device Class Definition for HID 1.11, section 6.2.2), so
 * nothing in the descriptor can be trusted.
 */

#include "hid_pad.h"

#include <string.h>

/* The same as in pano/input.h, which needs Zephyr */
#define PAD_UP     0x0001
#define PAD_DOWN   0x0002
#define PAD_LEFT   0x0004
#define PAD_RIGHT  0x0008
#define PAD_A      0x0010
#define PAD_B      0x0020
#define PAD_X      0x0040
#define PAD_Y      0x0080
#define PAD_L      0x0100
#define PAD_R      0x0200
#define PAD_SELECT 0x0400
#define PAD_START  0x0800

/* What a field is: a button from 1 to 32, or one of these */
#define BUTTON_LAST 32
#define FIELD_X     33
#define FIELD_Y     34
#define FIELD_HAT   35
#define FIELD_CROSS 36                  /* up, down, right, left */

#define USAGE(page, id)  ((uint32_t)(page) << 16 | (id))
#define USAGE_JOYSTICK   USAGE(1, 0x04)
#define USAGE_GAMEPAD    USAGE(1, 0x05)
#define USAGE_X          USAGE(1, 0x30)
#define USAGE_Y          USAGE(1, 0x31)
#define USAGE_HAT        USAGE(1, 0x39)
#define USAGE_CROSS      USAGE(1, 0x90)
#define USAGE_BUTTON     USAGE(9, 0)

#define USAGES       32
#define STACK        4
#define REPORTS      16
#define REPORT_BITS  4096

/* Items, without the two bits for their size */
#define ITEM_INPUT          0x80
#define ITEM_COLLECTION     0xA0
#define ITEM_END            0xC0
#define ITEM_USAGE_PAGE     0x04
#define ITEM_LOGICAL_MIN    0x14
#define ITEM_LOGICAL_MAX    0x24
#define ITEM_REPORT_SIZE    0x74
#define ITEM_REPORT_ID      0x84
#define ITEM_REPORT_COUNT   0x94
#define ITEM_PUSH           0xA4
#define ITEM_POP            0xB4
#define ITEM_USAGE          0x08
#define ITEM_USAGE_MIN      0x18
#define ITEM_USAGE_MAX      0x28
#define ITEM_LONG           0xFC
#define ITEM_TYPE           0x0C
#define TYPE_MAIN           0x00

#define INPUT_CONSTANT      0x01
#define INPUT_VARIABLE      0x02
#define COLLECTION_APPLICATION 1

struct globals {
	int32_t min, max;
	uint32_t max_unsigned;
	uint32_t size, count;
	uint16_t page;
	uint8_t report;
};

struct parser {
	struct globals now, stack[STACK];
	uint32_t usages[USAGES];
	uint32_t usage_min, usage_max;
	uint8_t usage_count, stack_count;
	bool range;
	struct {
		uint8_t number;
		uint16_t bits;
	} reports[REPORTS];
	uint8_t report_count;
	int depth;
	int pad_depth;                  /* of the collection that is a gamepad, or 0 */
};

static uint8_t field_of(uint32_t usage)
{
	if (usage > USAGE_BUTTON && usage <= USAGE_BUTTON + BUTTON_LAST) {
		return (uint8_t)(usage - USAGE_BUTTON);
	}
	if (usage >= USAGE_CROSS && usage < USAGE_CROSS + 4) {
		return (uint8_t)(FIELD_CROSS + (usage - USAGE_CROSS));
	}
	return usage == USAGE_X ? FIELD_X : usage == USAGE_Y ? FIELD_Y : usage == USAGE_HAT ? FIELD_HAT : 0;
}

/* The bits that a report has so far. NULL if there are too many reports. */
static uint16_t *report_bits(struct parser *parser)
{
	for (int i = 0; i < parser->report_count; i++) {
		if (parser->reports[i].number == parser->now.report) {
			return &parser->reports[i].bits;
		}
	}
	if (parser->report_count == REPORTS) {
		return NULL;
	}
	parser->reports[parser->report_count].number = parser->now.report;
	parser->reports[parser->report_count].bits = parser->now.report != 0 ? 8 : 0;
	return &parser->reports[parser->report_count++].bits;
}

static uint32_t usage_of(const struct parser *parser, uint32_t index)
{
	if (parser->range) {
		return index <= parser->usage_max - parser->usage_min ? parser->usage_min + index : 0;
	}
	if (parser->usage_count == 0) {
		return 0;
	}
	/* The last usage is for all values that are left. */
	return parser->usages[index < parser->usage_count ? index : parser->usage_count - 1U];
}

static bool add_input(struct hid_pad *pad, struct parser *parser, uint32_t flags)
{
	const struct globals *now = &parser->now;
	uint16_t *bits = report_bits(parser);

	if (bits == NULL || now->size > REPORT_BITS || now->count > REPORT_BITS ||
	    now->size * now->count > (uint32_t)REPORT_BITS - *bits) {
		return false;
	}
	if ((flags & INPUT_CONSTANT) == 0 && (flags & INPUT_VARIABLE) != 0 && parser->pad_depth != 0 && now->size >= 1 &&
	    now->size <= 32) {
		for (uint32_t i = 0; i < now->count && pad->count < HID_PAD_FIELDS; i++) {
			uint8_t what = field_of(usage_of(parser, i));
			struct hid_pad_field *field = &pad->fields[pad->count];

			if (what == 0) {
				continue;
			}
			field->min = now->min;
			/* Some devices write 255 as one byte, which means -1. */
			field->max = now->max < now->min && now->max_unsigned <= INT32_MAX ? (int32_t)now->max_unsigned : now->max;
			field->offset = (uint16_t)(*bits + i * now->size);
			field->report = now->report;
			field->bits = (uint8_t)now->size;
			field->what = what;
			if (what <= BUTTON_LAST && what > pad->buttons) {
				pad->buttons = what;
			}
			pad->count++;
		}
	}
	*bits = (uint16_t)(*bits + now->size * now->count);
	return true;
}

static bool main_item(struct hid_pad *pad, struct parser *parser, uint8_t item, uint32_t value)
{
	bool good = true;

	if (item == ITEM_INPUT) {
		good = add_input(pad, parser, value);
	} else if (item == ITEM_COLLECTION) {
		uint32_t usage = usage_of(parser, 0);

		parser->depth++;
		if (value == COLLECTION_APPLICATION && parser->pad_depth == 0 &&
		    (usage == USAGE_JOYSTICK || usage == USAGE_GAMEPAD)) {
			parser->pad_depth = parser->depth;
		}
	} else if (item == ITEM_END) {
		if (parser->pad_depth == parser->depth) {
			parser->pad_depth = 0;
		}
		parser->depth--;
		good = parser->depth >= 0;
	}
	parser->usage_count = 0;
	parser->range = false;
	parser->usage_min = 0;
	parser->usage_max = 0;
	return good;
}

static bool other_item(struct hid_pad *pad, struct parser *parser, uint8_t item, uint32_t value, int32_t number, size_t length)
{
	struct globals *now = &parser->now;
	/* A usage of 4 bytes brings its own page. */
	uint32_t usage = length == 4 ? value : USAGE(now->page, value);

	switch (item) {
	case ITEM_USAGE_PAGE:
		now->page = (uint16_t)value;
		break;
	case ITEM_LOGICAL_MIN:
		now->min = number;
		break;
	case ITEM_LOGICAL_MAX:
		now->max = number;
		now->max_unsigned = value;
		break;
	case ITEM_REPORT_SIZE:
		now->size = value;
		break;
	case ITEM_REPORT_COUNT:
		now->count = value;
		break;
	case ITEM_REPORT_ID:
		if (value == 0 || value > 255) {
			return false;
		}
		now->report = (uint8_t)value;
		pad->numbered = true;
		break;
	case ITEM_PUSH:
		if (parser->stack_count == STACK) {
			return false;
		}
		parser->stack[parser->stack_count++] = *now;
		break;
	case ITEM_POP:
		if (parser->stack_count == 0) {
			return false;
		}
		*now = parser->stack[--parser->stack_count];
		break;
	case ITEM_USAGE:
		if (parser->usage_count < USAGES) {
			parser->usages[parser->usage_count++] = usage;
		}
		break;
	case ITEM_USAGE_MIN:
		parser->usage_min = usage;
		break;
	case ITEM_USAGE_MAX:
		parser->usage_max = usage;
		parser->range = usage >= parser->usage_min;
		break;
	default:
		break;
	}
	return true;
}

bool hid_pad_parse(struct hid_pad *pad, const uint8_t *data, size_t size)
{
	struct parser parser;
	size_t at = 0;

	memset(pad, 0, sizeof(*pad));
	memset(&parser, 0, sizeof(parser));
	while (at < size) {
		uint8_t item = data[at] & 0xFC;
		size_t length = data[at] & 3;
		uint32_t value = 0;
		int32_t number;

		length = length == 3 ? 4 : length;
		at++;
		if (item == ITEM_LONG) {
			if (at >= size) {
				return false;
			}
			at += (size_t)data[at] + 2;
			continue;
		}
		if (length > size - at) {
			return false;
		}
		for (size_t i = 0; i < length; i++) {
			value |= (uint32_t)data[at + i] << (8 * i);
		}
		at += length;
		number = length == 1 ? (int8_t)value : length == 2 ? (int16_t)value : (int32_t)value;
		if (!((item & ITEM_TYPE) == TYPE_MAIN ? main_item(pad, &parser, item, value)
						      : other_item(pad, &parser, item, value, number, length))) {
			return false;
		}
	}
	return pad->count != 0;
}

/* A field's bits. Those behind the end of the report are missing. */
static bool field_value(const struct hid_pad_field *field, const uint8_t *data, size_t size, int32_t *value)
{
	uint32_t raw = 0;

	if (((size_t)field->offset + field->bits + 7) / 8 > size) {
		return false;
	}
	for (unsigned int i = 0; i < field->bits; i++) {
		unsigned int bit = field->offset + i;

		raw |= (uint32_t)(data[bit / 8] >> (bit % 8) & 1) << i;
	}
	if (field->min < 0 && field->bits < 32 && (raw >> (field->bits - 1) & 1) != 0) {
		raw |= UINT32_MAX << field->bits;
	}
	*value = (int32_t)raw;
	return true;
}

/* Which side of its range a stick is on: the outer quarters count. */
static uint16_t stick(const struct hid_pad_field *field, int32_t value, uint16_t low, uint16_t high)
{
	int64_t range = (int64_t)field->max - field->min, place = (int64_t)value - field->min;

	if (range <= 0) {
		return 0;
	}
	return place * 4 <= range ? low : place * 4 >= range * 3 ? high : 0;
}

/* The places of the buttons are only a custom. Most pads follow the PlayStation, and joysticks have the trigger first. */
static uint16_t button(const struct hid_pad *pad, uint8_t number)
{
	static const uint16_t pads[] = {PAD_X, PAD_A, PAD_B, PAD_Y, PAD_L, PAD_R, PAD_L, PAD_R, PAD_SELECT, PAD_START};
	static const uint16_t joysticks[] = {PAD_A, PAD_B, PAD_X, PAD_Y};

	if (pad->buttons <= 4) {
		return joysticks[number - 1];
	}
	return number <= sizeof(pads) / sizeof(pads[0]) ? pads[number - 1] : 0;
}

bool hid_pad_report(const struct hid_pad *pad, const uint8_t *data, size_t size, uint16_t *held)
{
	/* Clockwise from up. A hat in the middle has a value outside its range. */
	static const uint8_t hat[] = {PAD_UP, PAD_UP | PAD_RIGHT, PAD_RIGHT, PAD_DOWN | PAD_RIGHT,
				      PAD_DOWN, PAD_DOWN | PAD_LEFT, PAD_LEFT, PAD_UP | PAD_LEFT};
	static const uint8_t cross[] = {PAD_UP, PAD_DOWN, PAD_RIGHT, PAD_LEFT};
	uint16_t now = 0;
	bool any = false;

	for (int i = 0; i < pad->count; i++) {
		const struct hid_pad_field *field = &pad->fields[i];
		int32_t value;

		if ((pad->numbered && (size == 0 || data[0] != field->report)) || !field_value(field, data, size, &value)) {
			continue;
		}
		any = true;
		if (field->what <= BUTTON_LAST) {
			now |= value != 0 ? button(pad, field->what) : 0;
		} else if (field->what == FIELD_X) {
			now |= stick(field, value, PAD_LEFT, PAD_RIGHT);
		} else if (field->what == FIELD_Y) {
			now |= stick(field, value, PAD_UP, PAD_DOWN);
		} else if (field->what >= FIELD_CROSS) {
			now |= value != 0 ? cross[field->what - FIELD_CROSS] : 0;
		} else if (value >= field->min && value <= field->max) {
			int64_t steps = (int64_t)field->max - field->min + 1, place = (int64_t)value - field->min;

			if (steps == 8 || steps == 4) {
				now |= hat[place * 8 / steps];
			}
		}
	}
	if (any) {
		*held = now;
	}
	return any;
}

bool xbox_pad_report(const uint8_t *data, size_t size, uint16_t *held)
{
	static const uint16_t first[] = {PAD_UP, PAD_DOWN, PAD_LEFT, PAD_RIGHT, PAD_START, PAD_SELECT};
	static const uint16_t second[] = {PAD_L, PAD_R, 0, 0, PAD_A, PAD_B, PAD_X, PAD_Y};
	uint16_t now = 0;
	int16_t x, y;

	if (size < 14 || data[0] != 0 || data[1] < 14) {
		return false;
	}
	for (int i = 0; i < 8; i++) {
		now |= i < 6 && (data[2] >> i & 1) != 0 ? first[i] : 0;
		now |= (data[3] >> i & 1) != 0 ? second[i] : 0;
	}
	x = (int16_t)(data[6] | data[7] << 8);
	y = (int16_t)(data[8] | data[9] << 8);          /* up is positive */
	now |= x < -16384 ? PAD_LEFT : x > 16384 ? PAD_RIGHT : 0;
	now |= y < -16384 ? PAD_DOWN : y > 16384 ? PAD_UP : 0;
	*held = now;
	return true;
}
