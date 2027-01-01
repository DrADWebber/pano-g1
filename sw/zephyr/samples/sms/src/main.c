/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Starts a cartridge on the emulated Master System and lets it show its picture and play 440 Hz.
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
	ret = pano_sms_load(machine, PANO_SMS_NTSC, demo, sizeof(demo));
	if (ret != 0) {
		printk("cannot load the cartridge: %d\n", ret);
		return 0;
	}
	pano_display_set_mode(display, PANO_SMS_DISPLAY);
	display_blanking_off(display);
	ret = pano_audio_start(audio, PANO_AUDIO_MACHINE);
	if (ret != 0) {
		printk("no sound: %d\n", ret);
	}
	pano_machine_run(machine);
	k_msleep(90);
	pano_machine_set_input(machine, PANO_SMS_CONTROLLER_1(PANO_SMS_UP | PANO_SMS_1));
	/* Until a picture of the Master System has the keys, and then until the monitor has shown it */
	k_msleep(80);
	printk("shown\n");
	return 0;
}
