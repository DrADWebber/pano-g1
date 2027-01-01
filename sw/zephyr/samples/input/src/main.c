/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Prints what is held on USB keyboards and gamepads, whenever it changes.
 */

#include <pano/input.h>
#include <zephyr/kernel.h>
#include <zephyr/usb/usbh.h>

USBH_CONTROLLER_DEFINE(usb, DEVICE_DT_GET(DT_NODELABEL(usb0)));

int main(void)
{
	struct pano_input input;
	int ret = usbh_init(&usb);

	ret = ret != 0 ? ret : usbh_enable(&usb);
	if (ret != 0) {
		printk("no USB: %d\n", ret);
		return 0;
	}
	while (true) {
		if (pano_input_wait(&input, K_FOREVER) != 0) {
			continue;
		}
		printk("held: pads %04x %04x keys", input.pads[0], input.pads[1]);
		for (int usage = 0; usage < 256; usage++) {
			if (pano_input_key(&input, usage)) {
				printk(" %02x", usage);
			}
		}
		printk(".\n");
	}
	return 0;
}
