/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Starts a cartridge on the emulated Commodore 64 and lets it show its picture and play 440 Hz.
 */

#include <pano/audio.h>
#include <pano/display.h>
#include <pano/machine.h>
#include <zephyr/drivers/display.h>
#include <zephyr/kernel.h>

static const struct device *const audio = DEVICE_DT_GET(DT_NODELABEL(audio0));
static const struct device *const display = DEVICE_DT_GET(DT_CHOSEN(zephyr_display));
static const struct device *const machine = DEVICE_DT_GET(DT_NODELABEL(machine0));

static const uint8_t demo[] = {
#include "demo.inc"
};

int main(void)
{
	int ret;

	if (!device_is_ready(display) || !device_is_ready(machine)) {
		printk("no display or machine\n");
		return 0;
	}
	ret = pano_c64_load(machine, NULL, demo, sizeof(demo));
	if (ret != 0) {
		printk("cannot load the cartridge: %d\n", ret);
		return 0;
	}
	pano_display_set_mode(display, PANO_C64_DISPLAY);
	display_blanking_off(display);
	ret = pano_audio_start(audio, PANO_AUDIO_MACHINE);
	if (ret != 0) {
		printk("no sound: %d\n", ret);
	}
	pano_machine_run(machine);
	k_msleep(60);
	pano_machine_set_input(machine, PANO_C64_JOYSTICK_2(PANO_C64_UP | PANO_C64_LEFT));
	pano_c64_set_keys(machine, PANO_C64_KEY(7, 4));
	/* Until a picture of the C64 has the keys, and then until the monitor has shown it */
	k_msleep(80);
	printk("shown\n");
	return 0;
}
