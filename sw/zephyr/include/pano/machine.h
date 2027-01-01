/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * The emulated machine in the Pano G1's FPGA. See docs/spec/machines.md.
 *
 * pano_display_set_mode(display, PANO_LYNX_DISPLAY, PANO_C64_DISPLAY, PANO_NES_DISPLAY,
 * PANO_SMS_DISPLAY or PANO_ZX_DISPLAY) shows its picture.
 */

#ifndef PANO_MACHINE_H_
#define PANO_MACHINE_H_

#include <stddef.h>
#include <stdint.h>
#include <pano/display.h>
#include <zephyr/device.h>

/* What the FPGA has. An image has one of the machines, or none. */
enum pano_machine {
	PANO_MACHINE_NONE,
	PANO_MACHINE_LYNX,
	PANO_MACHINE_C64,
	PANO_MACHINE_NES,
	PANO_MACHINE_SMS,
	PANO_MACHINE_ZX,
};

enum pano_machine pano_machine_kind(const struct device *dev);

/* Four times 160x102 pixels */
#define PANO_LYNX_DISPLAY                                                                          \
	(PANO_DISPLAY_FOUR_TIMES | PANO_DISPLAY_RGB444 | PANO_DISPLAY_MACHINE | PANO_DISPLAY_BORDER(36))

/* The keys of the Lynx, for pano_machine_set_input() */
#define PANO_LYNX_A        0x0001
#define PANO_LYNX_B        0x0002
#define PANO_LYNX_OPTION_2 0x0004
#define PANO_LYNX_OPTION_1 0x0008
#define PANO_LYNX_RIGHT    0x0010
#define PANO_LYNX_LEFT     0x0020
#define PANO_LYNX_DOWN     0x0040
#define PANO_LYNX_UP       0x0080
#define PANO_LYNX_PAUSE    0x0100

/* Twice 320x240 pixels */
#define PANO_C64_DISPLAY (PANO_DISPLAY_TWICE | PANO_DISPLAY_RGB444 | PANO_DISPLAY_MACHINE)

/* The joysticks of the C64, for pano_machine_set_input() */
#define PANO_C64_UP    0x01
#define PANO_C64_DOWN  0x02
#define PANO_C64_LEFT  0x04
#define PANO_C64_RIGHT 0x08
#define PANO_C64_FIRE  0x10
#define PANO_C64_JOYSTICK_1(keys) (keys)
#define PANO_C64_JOYSTICK_2(keys) ((keys) << 8)
/* The RESTORE key, which is not part of the keyboard's matrix */
#define PANO_C64_RESTORE 0x8000

/* A key by its column (port A) and row (port B), for pano_c64_set_keys() */
#define PANO_C64_KEY(column, row) (1ULL << ((column) * 8 + (row)))

/* Twice 320x240 pixels. The NES has 256 of the 320, and pano_nes_load() makes the sides black. */
#define PANO_NES_DISPLAY (PANO_DISPLAY_TWICE | PANO_DISPLAY_RGB444 | PANO_DISPLAY_MACHINE)

/* The controllers of the NES, for pano_machine_set_input() */
#define PANO_NES_A      0x01
#define PANO_NES_B      0x02
#define PANO_NES_SELECT 0x04
#define PANO_NES_START  0x08
#define PANO_NES_UP     0x10
#define PANO_NES_DOWN   0x20
#define PANO_NES_LEFT   0x40
#define PANO_NES_RIGHT  0x80
#define PANO_NES_CONTROLLER_1(keys) (keys)
#define PANO_NES_CONTROLLER_2(keys) ((keys) << 8)

/* Twice 320x240 pixels, with a border */
#define PANO_SMS_DISPLAY (PANO_DISPLAY_TWICE | PANO_DISPLAY_RGB444 | PANO_DISPLAY_MACHINE)

/* The controllers of the Master System, for pano_machine_set_input(). The SG-1000 and the Game Gear have the same. */
#define PANO_SMS_UP     0x01
#define PANO_SMS_DOWN   0x02
#define PANO_SMS_LEFT   0x04
#define PANO_SMS_RIGHT  0x08
#define PANO_SMS_1      0x10
#define PANO_SMS_2      0x20
#define PANO_SMS_PAUSE  0x40            /* on the console. The Game Gear's is Start */
#define PANO_SMS_RESET  0x80            /* on the console */
#define PANO_SMS_CONTROLLER_1(keys) (keys)
#define PANO_SMS_CONTROLLER_2(keys) ((keys) << 8)

enum pano_sms_model {
	PANO_SMS_NTSC,
	PANO_SMS_PAL,
	PANO_SMS_GAME_GEAR,
	PANO_SMS_SG1000,
};

/* Twice 320x240 pixels, with a border */
#define PANO_ZX_DISPLAY (PANO_DISPLAY_TWICE | PANO_DISPLAY_RGB444 | PANO_DISPLAY_MACHINE)

/* A Kempston joystick for the Spectrum, and the tape, for pano_machine_set_input() */
#define PANO_ZX_RIGHT  0x01
#define PANO_ZX_LEFT   0x02
#define PANO_ZX_DOWN   0x04
#define PANO_ZX_UP     0x08
#define PANO_ZX_FIRE   0x10
#define PANO_ZX_PLAY   0x20             /* the tape runs */
#define PANO_ZX_REWIND 0x40             /* while it does not run */

/* A key for pano_zx_set_keys(). The rows are the address bits of the Spectrum's keyboard: 0 Caps Shift to V, 1 A to G,
 * 2 Q to T, 3 1 to 5, 4 0 to 6, 5 P to Y, 6 Enter to H, 7 Space to B. Key 0 is the outer one.
 */
#define PANO_ZX_KEY(row, key) (1ULL << ((row) * 8 + (key)))
#define PANO_ZX_CAPS_SHIFT    PANO_ZX_KEY(0, 0)
#define PANO_ZX_SYMBOL_SHIFT  PANO_ZX_KEY(7, 1)
#define PANO_ZX_ENTER         PANO_ZX_KEY(6, 0)
#define PANO_ZX_SPACE         PANO_ZX_KEY(7, 0)

enum pano_zx_model {
	PANO_ZX_48K,
	PANO_ZX_128K,
};

/* Stops the machine and gives it a cartridge or a program: a .lnx file, the bare contents of a cartridge of 64,
 * 128, 256 or 512 KB, or a .o program with the letters BS93. The image is copied.
 *
 * Returns 0, -EINVAL for anything else, -ENODEV if the FPGA has no Lynx, or -EIO if the machine does not stop.
 */
int pano_lynx_load(const struct device *dev, const uint8_t *image, size_t size);

/* The C64's own ROMs. They are not part of this project. */
struct pano_c64_roms {
	const uint8_t *basic;           /* 8 KB */
	const uint8_t *kernal;          /* 8 KB */
	const uint8_t *characters;      /* 4 KB */
};

/* Stops the machine and gives it its ROMs, and a cartridge if there is one: a .crt file of type 0, 5, 7, 19 or 32.
 * Everything is copied. A few cartridges need no ROMs.
 *
 * Returns 0, -EINVAL for a file that it cannot use, -ENODEV if the FPGA has no C64, or -EIO if the machine does not
 * stop.
 */
int pano_c64_load(const struct device *dev, const struct pano_c64_roms *roms, const uint8_t *cart, size_t size);

/* Copies a .prg file, or the first program of a .t64 file, into the running machine's RAM and types RUN. The machine must be ready for that, about 3 s
 * after its start. Returns 0, -EINVAL or -EIO.
 */
int pano_c64_run_program(const struct device *dev, const uint8_t *prg, size_t size);

/* The keys that are down from now on, as a sum of PANO_C64_KEY() */
void pano_c64_set_keys(const struct device *dev, uint64_t keys);

/* Stops the machine and gives it a cartridge: a .nes file for one of the boards in docs/spec/machines.md. It is copied.
 *
 * Returns 0, -EINVAL for a file that it cannot use, -ENOTSUP for another board, -ENODEV if the FPGA has no NES, or -EIO
 * if the machine does not stop.
 */
int pano_nes_load(const struct device *dev, const uint8_t *cart, size_t size);

/* Stops the machine and gives it a cartridge: a .sms, .gg or .sg file of up to 1 MB. It is copied.
 *
 * Returns 0, -EINVAL for a file that it cannot use, -ENODEV if the FPGA has no Master System, or -EIO if the machine
 * does not stop.
 */
int pano_sms_load(const struct device *dev, enum pano_sms_model model, const uint8_t *cart, size_t size);

/* Stops the machine and gives it its ROM, of up to 16 KB, or 32 KB for a 128K. The original ROMs are not part of this
 * project. It is copied, the RAM is cleared, and there is no tape.
 *
 * Returns 0, -EINVAL for a ROM of another size, -ENODEV if the FPGA has no Spectrum, or -EIO if the machine does not
 * stop.
 */
int pano_zx_load(const struct device *dev, enum pano_zx_model model, const uint8_t *rom, size_t size);

/* The next two follow pano_zx_load(), before the machine runs. */

/* Puts in a tape: a .tap or .tzx file. It is copied. PANO_ZX_PLAY lets it run, which takes as long as the original.
 *
 * Returns 0, -EINVAL for a damaged file, -ENOTSUP if it has a kind of block that we do not know, or -ENOSPC.
 */
int pano_zx_set_tape(const struct device *dev, const uint8_t *file, size_t size);

/* The machine starts in the middle of a program: a .sna, .z80 or .szx file. A 128K also takes one of a 48K.
 *
 * Returns 0, -EINVAL for a damaged file, or -ENOTSUP if it is for another machine. After an error, load the ROM again.
 */
int pano_zx_load_snapshot(const struct device *dev, const uint8_t *file, size_t size);

/* The keys that are down from now on, as a sum of PANO_ZX_KEY() */
void pano_zx_set_keys(const struct device *dev, uint64_t keys);

/* Starts the machine, or lets it go on after a pause. A cartridge takes some seconds to load. */
void pano_machine_run(const struct device *dev);

/* Stops time in the machine. Returns when all its data is in the SDRAM, or -EIO. */
int pano_machine_pause(const struct device *dev);

/* What the player holds down from now on */
void pano_machine_set_input(const struct device *dev, uint16_t keys);

#endif
