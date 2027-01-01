/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Tests Zephyr's own SPI flash and watchdog drivers, and both ways back into the loader. It restarts
 * twice, and keeps count in a spare flash sector.
 */

#include <string.h>
#include <zephyr/drivers/flash.h>
#include <zephyr/drivers/hwinfo.h>
#include <zephyr/drivers/watchdog.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/printk.h>
#include <zephyr/sys/reboot.h>

#define IDENTITY 0xF0000
#define SCRATCH  0xE0000
#define SECTOR   0x10000

static const struct device *const flash = DEVICE_DT_GET(DT_NODELABEL(flash0));
static const struct device *const wdt = DEVICE_DT_GET(DT_ALIAS(watchdog0));

static void check(bool ok, const char *what)
{
	if (!ok) {
		printk("FAILED: %s\n", what);
		k_sleep(K_FOREVER);
	}
}

static void watch(uint32_t timeout_ms)
{
	const struct wdt_timeout_cfg config = {
		.window.max = timeout_ms,
		.flags = WDT_FLAG_RESET_SOC,
	};

	check(wdt_install_timeout(wdt, &config) == 0, "watchdog timeout");
	check(wdt_setup(wdt, 0) == 0, "watchdog setup");
}

int main(void)
{
	static uint8_t back[600];
	uint32_t cause = 0;
	uint8_t run;

	check(device_is_ready(flash) && device_is_ready(wdt), "devices ready");
	check(flash_read(flash, IDENTITY, back, 4) == 0 && memcmp(back, "PG1M", 4) == 0, "identity");
	check(flash_read(flash, SCRATCH, &run, 1) == 0, "run count");
	check(hwinfo_get_reset_cause(&cause) == 0, "reset cause");
	check((cause == RESET_WATCHDOG) == (run != 0xFF), "reset cause matches");
	printk("run %u\n", run == 0xFF ? 1 : 3 - run);

	if (run == 0xFF) {
		static uint8_t data[600];

		watch(1000);
		for (int i = 0; i < sizeof(data); i++) {
			data[i] = i * 7 + (i >> 8);
		}
		/* Crosses three pages, starting in the middle of one */
		check(flash_erase(flash, SCRATCH, SECTOR) == 0, "erase");
		check(flash_write(flash, SCRATCH + 0x1F0, data, sizeof(data)) == 0, "write");
		check(flash_read(flash, SCRATCH + 0x1F0, back, sizeof(back)) == 0, "read");
		check(memcmp(data, back, sizeof(data)) == 0, "data");
		for (int i = 0; i < 5; i++) {
			k_msleep(5);
			check(wdt_feed(wdt, 0) == 0, "feed");
		}
		check(wdt_disable(wdt) == 0, "disable");
		run = 1;
		check(flash_write(flash, SCRATCH, &run, 1) == 0, "count");
		printk("rebooting\n");
		k_msleep(5);		/* let the UART finish */
		sys_reboot(SYS_REBOOT_COLD);
	} else if (run == 1) {
		run = 0;
		check(flash_write(flash, SCRATCH, &run, 1) == 0, "count");
		printk("hanging\n");
		watch(20);
		k_msleep(1000);
		check(false, "the watchdog did not work");
	}
	printk("board test passed\n");
	return 0;
}
