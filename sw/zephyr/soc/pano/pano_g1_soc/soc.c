/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#include <zephyr/devicetree.h>
#include <zephyr/init.h>
#include <zephyr/irq.h>
#include <zephyr/sys/reboot.h>
#include <zephyr/sys/sys_io.h>

#define WDT_BASE  DT_REG_ADDR(DT_NODELABEL(wdt0))
#define WDT_CSR0  (WDT_BASE + 0x0)
#define WDT_CSR1  (WDT_BASE + 0x4)
#define WDT_WIDTH (WDT_BASE + 0xC)
#define WDT_RESTART_AND_ENABLE 0x6

/* The network loader starts us with the watchdog running, so that it gets control back if we do not
 * start properly. Reaching this point is proof enough. An application that uses the watchdog driver must
 * call wdt_setup() within 21 seconds of the start instead.
 */
static int stop_loader_watchdog(void)
{
	if (!IS_ENABLED(CONFIG_WATCHDOG)) {
		sys_write32(0, WDT_CSR0);
		sys_write32(0, WDT_CSR1);
	}
	return 0;
}

SYS_INIT(stop_loader_watchdog, APPLICATION, 99);

/* Resets into the network loader, which waits a minute before it starts us again. */
void sys_arch_reboot(int type)
{
	ARG_UNUSED(type);
	(void)irq_lock();
	sys_write32(0, WDT_WIDTH);
	sys_write32(WDT_RESTART_AND_ENABLE, WDT_CSR0);
	for (;;) {
	}
}
