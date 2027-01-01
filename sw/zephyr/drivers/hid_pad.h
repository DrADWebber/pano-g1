/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Reports of USB gamepads. This file knows nothing of Zephyr, so that it can be tested on its own.
 */

#ifndef HID_PAD_H_
#define HID_PAD_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define HID_PAD_FIELDS 40

/* One value in a report */
struct hid_pad_field {
	int32_t min, max;
	uint16_t offset;                /* in bits, from the start of the report with its number */
	uint8_t report;                 /* the report's number, or 0 */
	uint8_t bits;
	uint8_t what;
};

struct hid_pad {
	struct hid_pad_field fields[HID_PAD_FIELDS];
	uint8_t count;
	uint8_t buttons;                /* the highest number of a button */
	bool numbered;                  /* reports start with their number */
};

/* Reads a report descriptor. Returns false if it does not describe a gamepad or joystick. */
bool hid_pad_parse(struct hid_pad *pad, const uint8_t *data, size_t size);

/* Reads a report. Returns false, and leaves "held" alone, if the report says nothing about the pad.
 * "held" gets the PANO_PAD bits.
 */
bool hid_pad_report(const struct hid_pad *pad, const uint8_t *data, size_t size, uint16_t *held);

/* The same for pads with the protocol of the Xbox 360, which have no report descriptor */
bool xbox_pad_report(const uint8_t *data, size_t size, uint16_t *held);

#endif /* HID_PAD_H_ */
