/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Starts a small ROM on the emulated ZX Spectrum, with a tape, and lets it show its picture and play 440 Hz.
 */

#include <pano/audio.h>
#include <pano/display.h>
#include <pano/machine.h>
#include <zephyr/drivers/display.h>
#include <zephyr/kernel.h>

#include "demo.h"

static const struct device *const audio = DEVICE_DT_GET(DT_NODELABEL(audio0));
static const struct device *const display = DEVICE_DT_GET(DT_CHOSEN(zephyr_display));
static const struct device *const machine = DEVICE_DT_GET(DT_NODELABEL(machine0));

int main(void)
{
	int ret;

	if (!device_is_ready(display) || !device_is_ready(machine)) {
		printk("no display or machine\n");
		return 0;
	}
	ret = pano_zx_load(machine, PANO_ZX_48K, demo, sizeof(demo));
	if (ret == 0) {
		ret = pano_zx_set_tape(machine, tape, sizeof(tape));
	}
	if (ret != 0) {
		printk("cannot load the ROM or the tape: %d\n", ret);
		return 0;
	}
	pano_display_set_mode(display, PANO_ZX_DISPLAY);
	display_blanking_off(display);
	ret = pano_audio_start(audio, PANO_AUDIO_MACHINE);
	if (ret != 0) {
		printk("no sound: %d\n", ret);
	}
	pano_machine_run(machine);
	k_msleep(90);
	pano_zx_set_keys(machine, PANO_ZX_SPACE | PANO_ZX_KEY(7, 2));
	pano_machine_set_input(machine, PANO_ZX_UP | PANO_ZX_RIGHT | PANO_ZX_PLAY);
	/* Until a picture of the Spectrum has the keys, and then until the monitor has shown it */
	k_msleep(80);
	printk("shown\n");
	return 0;
}
