/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
/*
 * Exercises every part of the first CPU system: timer sleeps, GPIO, and interrupt-driven UART input
 * and output. Characters typed at the console are echoed in upper case by an interrupt handler.
 */

#include <ctype.h>

#include <zephyr/device.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/printk.h>

static const struct device *const uart = DEVICE_DT_GET(DT_CHOSEN(zephyr_console));
static const struct gpio_dt_spec leds[] = {
	GPIO_DT_SPEC_GET(DT_NODELABEL(led_red), gpios),
	GPIO_DT_SPEC_GET(DT_NODELABEL(led_green), gpios),
	GPIO_DT_SPEC_GET(DT_NODELABEL(led_blue), gpios),
};
static const struct gpio_dt_spec button = GPIO_DT_SPEC_GET(DT_ALIAS(sw0), gpios);

K_MSGQ_DEFINE(rx_queue, sizeof(uint8_t), 32, 1);

static void uart_isr(const struct device *dev, void *user_data)
{
	uint8_t c;

	ARG_UNUSED(user_data);
	/* The driver only re-reads the interrupt status in uart_irq_update(). */
	for (uart_irq_update(dev); uart_irq_rx_ready(dev); uart_irq_update(dev)) {
		if (uart_fifo_read(dev, &c, 1) == 1) {
			(void)k_msgq_put(&rx_queue, &c, K_NO_WAIT);
		}
	}
}

int main(void)
{
	uint8_t c;

	printk("panel: start\n");
	for (size_t i = 0; i < ARRAY_SIZE(leds); i++) {
		(void)gpio_pin_configure_dt(&leds[i], GPIO_OUTPUT_INACTIVE);
	}
	(void)gpio_pin_configure_dt(&button, GPIO_INPUT);

	for (size_t i = 0; i < ARRAY_SIZE(leds); i++) {
		int64_t before = k_uptime_ticks();

		(void)gpio_pin_set_dt(&leds[i], 1);
		k_msleep(1);
		(void)gpio_pin_set_dt(&leds[i], 0);
		printk("panel: led %u, slept %s\n", (unsigned int)i,
		       k_uptime_ticks() > before ? "ok" : "too short");
	}

	uart_irq_callback_set(uart, uart_isr);
	uart_irq_rx_enable(uart);
	printk("panel: ready\n");

	while (true) {
		if (k_msgq_get(&rx_queue, &c, K_MSEC(1)) == 0) {
			uart_poll_out(uart, toupper(c));
		}
		(void)gpio_pin_set_dt(&leds[2], gpio_pin_get_dt(&button));
	}
	return 0;
}
