/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * A small ROM for the Spectrum, assembled by hand, and a tape with one byte.
 */

static const uint8_t demo[] = {
	0xF3,                 /* di */
	0x31, 0x00, 0xC0,     /* ld sp,0xC000 */

	/* The colours: 16 columns, twice */
	0x21, 0x00, 0x58,     /* ld hl,0x5800 */
	0x7D,                 /* columns: ld a,l */
	0xE6, 0x0F,           /* and 15 */
	0x87, 0x87, 0x87,     /* add a,a, three times */
	0x77,                 /* ld (hl),a */
	0x23,                 /* inc hl */
	0x7C,                 /* ld a,h */
	0xFE, 0x5B,           /* cp 0x5B */
	0x20, 0xF3,           /* jr nz,columns */

	/* A white square in line 12, column 12 */
	0x21, 0x8C, 0x48,     /* ld hl,0x488C */
	0x36, 0xFF,           /* square: ld (hl),0xFF */
	0x24,                 /* inc h */
	0x7C,                 /* ld a,h */
	0xFE, 0x50,           /* cp 0x50 */
	0x20, 0xF8,           /* jr nz,square */
	0x3E, 0x47,           /* ld a,0x47 */
	0x32, 0x8C, 0x59,     /* ld (0x598C),a */

	/* The tape makes the second character white */
	0x3E, 0x7F,           /* keys: ld a,0x7F */
	0xDB, 0xFE,           /* in a,(0xFE) */
	0x47,                 /* ld b,a */
	0xCB, 0x70,           /* bit 6,b */
	0x28, 0x05,           /* jr z,border */
	0x3E, 0x78,           /* ld a,0x78 */
	0x32, 0x01, 0x58,     /* ld (0x5801),a */

	/* The keys are the colour of the border, and the joystick that of the first character */
	0x78,                 /* border: ld a,b */
	0x2F,                 /* cpl */
	0xE6, 0x07,           /* and 7 */
	0x5F,                 /* ld e,a */
	0x0C,                 /* inc c */
	0x79,                 /* ld a,c */
	0xE6, 0x10,           /* and 16: the speaker */
	0xB3,                 /* or e */
	0xD3, 0xFE,           /* out (0xFE),a */
	0xDB, 0x1F,           /* in a,(0x1F) */
	0x07, 0x07, 0x07,     /* rlca, three times */
	0x32, 0x00, 0x58,     /* ld (0x5800),a */
	0x18, 0xDC,           /* jr keys */
};

/* A .tap file: the length, the block's type, a byte and the sum of both */
static const uint8_t tape[] = {0x03, 0x00, 0x00, 0x55, 0x55};
