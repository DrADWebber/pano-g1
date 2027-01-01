/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#include "game.h"

#include <errno.h>
#include <pano/audio.h>
#include <pano/display.h>
#include <stdio.h>
#include <string.h>
#include <zephyr/drivers/display.h>
#include <zephyr/kernel.h>

#include "files.h"
#include "keymap.h"

#define KEY_F10 0x43
#define KEY_F11 0x44
#define KEY_F12 0x45

static const struct device *const audio = DEVICE_DT_GET(DT_NODELABEL(audio0));
static const struct device *const display = DEVICE_DT_GET(DT_CHOSEN(zephyr_display));
static const struct device *const machine = DEVICE_DT_GET(DT_NODELABEL(machine0));

static const struct game_machine machines[] = {
	[PANO_MACHINE_LYNX] = {"Atari Lynx", "lynx", ".lnx.o.lyx.", {NULL, NULL}, PANO_LYNX_DISPLAY},
	[PANO_MACHINE_C64] = {"Commodore 64", "c64", ".prg.crt.t64.", {NULL, NULL}, PANO_C64_DISPLAY},
	[PANO_MACHINE_NES] = {"NES", "nes", ".nes.", {NULL, NULL}, PANO_NES_DISPLAY},
	[PANO_MACHINE_SMS] = {"Sega Master System", "sms", ".sms.gg.sg.", {"60 Hz", "50 Hz"}, PANO_SMS_DISPLAY},
	[PANO_MACHINE_ZX] = {"ZX Spectrum", "spectrum", ".tap.tzx.sna.z80.szx.", {"48K", "128K"}, PANO_ZX_DISPLAY},
};

bool game_option;

/* What a user of the original would do after switching it on. Times are since the step before. */
struct step {
	uint16_t ms;
	enum {
		PRESS,                          /* the keys, until the next step */
		LOAD,                           /* a program into the C64 */
		TAPE,                           /* runs */
		END,
	} what;
	uint64_t keys;
};

#define ZX_J PANO_ZX_KEY(6, 3)
#define ZX_P PANO_ZX_KEY(5, 0)

static const struct step nothing_to_do[] = {{0, END, 0}};
static const struct step c64_program[] = {{3000, LOAD, 0}, {0, END, 0}};
/* LOAD "" */
static const struct step tape_48k[] = {
	{2500, PRESS, ZX_J},
	{120, PRESS, 0},
	{120, PRESS, PANO_ZX_SYMBOL_SHIFT | ZX_P},
	{120, PRESS, 0},
	{120, PRESS, PANO_ZX_SYMBOL_SHIFT | ZX_P},
	{120, PRESS, 0},
	{120, PRESS, PANO_ZX_ENTER},
	{120, PRESS, 0},
	{0, TAPE, 0},
	{0, END, 0},
};
/* The first line of its menu */
static const struct step tape_128k[] = {{3500, PRESS, PANO_ZX_ENTER}, {120, PRESS, 0}, {0, TAPE, 0}, {0, END, 0}};

static bool there;
static bool tape_runs;
static const struct step *step = nothing_to_do;
static uint64_t step_keys;
static uint32_t step_time;                      /* how long the game has been at this step */
static __noinit uint8_t program[65536 + 1024];
static size_t program_size;

const struct game_machine *game_machine(void)
{
	enum pano_machine kind = pano_machine_kind(machine);

	return kind != PANO_MACHINE_NONE ? &machines[kind] : NULL;
}

bool game_is_there(void)
{
	return there;
}

/* ROMs are in the folder "roms" of the stick, or of its folder "emu". */
static int read_rom(const char *folder, const char *name, uint8_t *to, size_t size)
{
	static const char *const places[] = {FILES_ROOT "/emu", FILES_ROOT};
	char path[96];
	int ret = -ENOENT;

	for (size_t i = 0; i < ARRAY_SIZE(places) && ret == -ENOENT; i++) {
		snprintf(path, sizeof(path), "%s/roms/%s/%s", places[i], folder, name);
		if (files_exists(path)) {
			ret = files_read_exactly(path, to, size);
		}
	}
	return ret;
}

static const char *start_c64(const char *name, const uint8_t *data, size_t size)
{
	static uint8_t basic[8192], kernal[8192], characters[4096];
	static const struct pano_c64_roms roms = {.basic = basic, .kernal = kernal, .characters = characters};
	bool is_cart = files_has_end(name, ".crt."), has_roms = read_rom("c64", "basic.rom", basic, sizeof(basic)) == 0 &&
		     read_rom("c64", "kernal.rom", kernal, sizeof(kernal)) == 0 &&
		     read_rom("c64", "chargen.rom", characters, sizeof(characters)) == 0;

	if (is_cart) {
		return pano_c64_load(machine, has_roms ? &roms : NULL, data, size) == 0 ? NULL : "The cartridge cannot be used";
	}
	if (!has_roms) {
		return "roms/c64 needs basic.rom, kernal.rom and chargen.rom";
	}
	if (size > sizeof(program)) {
		return "The program is too long";
	}
	memcpy(program, data, size);
	program_size = size;
	step = c64_program;
	return pano_c64_load(machine, &roms, NULL, 0) == 0 ? NULL : "The C64 does not start";
}

static int load_zx(bool big)
{
	static uint8_t rom[32768];
	int ret;

	if (big) {
		ret = read_rom("spectrum", "zx128-0.rom", rom, 16384);
		ret = ret != 0 ? ret : read_rom("spectrum", "zx128-1.rom", rom + 16384, 16384);
	} else {
		ret = read_rom("spectrum", "zx48.rom", rom, 16384);
	}
	return ret != 0 ? ret : pano_zx_load(machine, big ? PANO_ZX_128K : PANO_ZX_48K, rom, big ? 32768 : 16384);
}

static const char *start_zx(const char *name, const uint8_t *data, size_t size)
{
	static const char no_rom[] = "roms/spectrum needs zx48.rom", no_roms[] = "roms/spectrum needs zx128-0.rom and zx128-1.rom";
	int ret;

	if (load_zx(game_option) != 0) {
		return game_option ? no_roms : no_rom;
	}
	if (files_has_end(name, ".tap.tzx.")) {
		ret = pano_zx_set_tape(machine, data, size);
		step = game_option ? tape_128k : tape_48k;
		return ret == 0 ? NULL : ret == -ENOTSUP ? "The tape has a block of an unknown kind" : "The tape is damaged";
	}
	ret = pano_zx_load_snapshot(machine, data, size);
	if (ret == -ENOTSUP && !game_option) {
		/* It may be one of a 128K. */
		if (load_zx(true) != 0) {
			return no_roms;
		}
		ret = pano_zx_load_snapshot(machine, data, size);
	}
	return ret == 0 ? NULL : ret == -ENOTSUP ? "The snapshot is of another machine" : "The snapshot is damaged";
}

const char *game_start(const char *name, const uint8_t *data, size_t size)
{
	enum pano_sms_model model = files_has_end(name, ".gg.") ? PANO_SMS_GAME_GEAR
				    : files_has_end(name, ".sg.") ? PANO_SMS_SG1000
				    : game_option ? PANO_SMS_PAL : PANO_SMS_NTSC;
	const char *wrong = NULL;
	int ret = 0;

	there = false;
	tape_runs = false;
	step = nothing_to_do;
	step_keys = 0;
	step_time = 0;
	switch (pano_machine_kind(machine)) {
	case PANO_MACHINE_LYNX:
		ret = pano_lynx_load(machine, data, size);
		break;
	case PANO_MACHINE_C64:
		wrong = start_c64(name, data, size);
		break;
	case PANO_MACHINE_NES:
		ret = pano_nes_load(machine, data, size);
		break;
	case PANO_MACHINE_SMS:
		ret = pano_sms_load(machine, model, data, size);
		break;
	case PANO_MACHINE_ZX:
		wrong = start_zx(name, data, size);
		break;
	default:
		ret = -ENODEV;
		break;
	}
	if (ret != 0) {
		wrong = ret == -ENOTSUP ? "The cartridge has a board that we do not have" : "This is not a file for this machine";
	}
	there = wrong == NULL;
	return wrong;
}

/* Does what is due. */
static void do_steps(uint32_t passed)
{
	step_time += passed;
	while (step->what != END && step_time >= step->ms) {
		step_time -= step->ms;
		switch (step->what) {
		case PRESS:
			step_keys = step->keys;
			break;
		case LOAD:
			(void)pano_c64_run_program(machine, program, program_size);
			break;
		default:
			tape_runs = true;
			break;
		}
		step++;
	}
}

static void send_keys(enum pano_machine kind, const struct pano_input *input)
{
	struct machine_keys to = keymap(kind, input);

	if (kind == PANO_MACHINE_ZX) {
		/* A tape rewinds only while it does not run. */
		to.input |= tape_runs ? PANO_ZX_PLAY : pano_input_key(input, KEY_F10) ? PANO_ZX_REWIND : 0;
		pano_zx_set_keys(machine, to.keys | step_keys);
	} else if (kind == PANO_MACHINE_C64) {
		pano_c64_set_keys(machine, to.keys);
	}
	pano_machine_set_input(machine, to.input);
}

/* Takes away the keys that have been held since the menu. The game must not see them. */
static void ignore(struct pano_input *input, struct pano_input *old)
{
	for (size_t i = 0; i < ARRAY_SIZE(input->keys); i++) {
		old->keys[i] &= input->keys[i];
		input->keys[i] &= ~old->keys[i];
	}
	for (size_t i = 0; i < ARRAY_SIZE(input->pads); i++) {
		old->pads[i] &= input->pads[i];
		input->pads[i] &= (uint16_t)~old->pads[i];
	}
}

void game_play(void)
{
	const struct game_machine *info = game_machine();
	enum pano_machine kind = pano_machine_kind(machine);
	struct pano_input input, old;
	int64_t last = k_uptime_get();
	bool tape_key = false;

	if (!there) {
		return;
	}
	pano_input_get(&old);
	pano_display_set_mode(display, info->display);
	(void)pano_audio_start(audio, PANO_AUDIO_MACHINE);
	pano_machine_run(machine);
	while (true) {
		bool key;

		(void)pano_input_wait(&input, K_MSEC(10));
		ignore(&input, &old);
		if (pano_input_key(&input, KEY_F12) ||
		    (input.pads[0] & (PANO_PAD_SELECT | PANO_PAD_START)) == (PANO_PAD_SELECT | PANO_PAD_START)) {
			break;
		}
		key = pano_input_key(&input, KEY_F11);
		if (key && !tape_key) {
			tape_runs = !tape_runs;
		}
		tape_key = key;
		do_steps((uint32_t)k_uptime_delta(&last));
		send_keys(kind, &input);
	}
	/* Nothing stays pressed while the machine waits. */
	send_keys(kind, &(struct pano_input){0});
	(void)pano_machine_pause(machine);
	/* Silence. The codec stays on, because it takes 0.1 s to start. */
	(void)pano_audio_start(audio, PANO_AUDIO_SAMPLES);
	pano_display_set_mode(display, 0);
}
