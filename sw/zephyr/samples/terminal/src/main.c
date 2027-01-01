/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Prints more lines than the monitor can hold, then some colours. check_terminal.py knows what should be left.
 */

#include <zephyr/drivers/uart.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>

LOG_MODULE_REGISTER(sample);

int main(void)
{
	for (int i = 1; i <= 60; i++) {
		printk("line %d of 60, which the terminal has to scroll\n", i);
		if (i % 7 == 0) {
			k_msleep(2);
		}
	}
	printk("\n\x1b[1;32mgreen\x1b[0m \x1b[31mred\x1b[0m \x1b[30;43m on brown \x1b[0m \x1b[7mreverse\x1b[0m\n");
	for (int i = 0; i < 9; i++) {
		printk("0123456789");
	}
	printk("\nwrong\rright\x1b[5;70Hat 5, 70\x1b[29;1H");
	LOG_WRN("from the log");
	k_msleep(100);
	/* Only on the UART, for the test */
	for (const char *s = "drawn\n"; *s != 0; s++) {
		uart_poll_out(DEVICE_DT_GET(DT_CHOSEN(zephyr_console)), *s);
	}
	return 0;
}
