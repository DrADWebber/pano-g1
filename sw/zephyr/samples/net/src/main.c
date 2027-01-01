/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Gets an address by DHCP, and then sends everything back that arrives on port 7, by UDP and TCP. Text that
 * arrives on port 8 by UDP goes to the monitor.
 */

#include <pano/terminal.h>
#include <zephyr/kernel.h>
#include <zephyr/net/net_if.h>
#include <zephyr/net/dhcpv4.h>
#include <zephyr/net/net_mgmt.h>
#include <zephyr/net/socket.h>
#include <zephyr/sys/printk.h>

#define ECHO_PORT 7
#define TEXT_PORT 8

static struct net_mgmt_event_callback address_callback, link_callback;

static void on_address(struct net_mgmt_event_callback *cb, uint64_t event, struct net_if *iface)
{
	char text[NET_IPV4_ADDR_LEN];

	ARG_UNUSED(cb);
	ARG_UNUSED(event);
	printk("net: address %s\n",
	       net_addr_ntop(NET_AF_INET, &iface->config.dhcpv4.requested_ip, text, sizeof(text)));
}

static void on_link(struct net_mgmt_event_callback *cb, uint64_t event, struct net_if *iface)
{
	ARG_UNUSED(cb);
	ARG_UNUSED(iface);
	printk("net: link %s\n", event == NET_EVENT_IF_UP ? "up" : "down");
}

static int open_port(int type, int proto, uint16_t port)
{
	struct sockaddr_in address = {
		.sin_family = AF_INET, .sin_port = htons(port), .sin_addr = {.s_addr = htonl(INADDR_ANY)},
	};
	int s = zsock_socket(AF_INET, type, proto);

	if (s < 0 || zsock_bind(s, (struct sockaddr *)&address, sizeof(address)) != 0) {
		printk("net: no socket, error %d\n", errno);
	}
	return s;
}

static void udp_echo(void *p1, void *p2, void *p3)
{
	static uint8_t data[1500];
	int s = open_port(SOCK_DGRAM, IPPROTO_UDP, ECHO_PORT);

	ARG_UNUSED(p1);
	ARG_UNUSED(p2);
	ARG_UNUSED(p3);
	for (;;) {
		struct sockaddr from;
		socklen_t size = sizeof(from);
		ssize_t n = zsock_recvfrom(s, data, sizeof(data), 0, &from, &size);

		if (n >= 0) {
			(void)zsock_sendto(s, data, n, 0, &from, size);
		}
	}
}

K_THREAD_DEFINE(udp_echo_thread, 2048, udp_echo, NULL, NULL, NULL, 7, 0, 0);

static void show_text(void *p1, void *p2, void *p3)
{
	static uint8_t text[1472];
	int s = open_port(SOCK_DGRAM, IPPROTO_UDP, TEXT_PORT);

	ARG_UNUSED(p1);
	ARG_UNUSED(p2);
	ARG_UNUSED(p3);
	for (;;) {
		ssize_t n = zsock_recv(s, text, sizeof(text), 0);

		for (ssize_t done = 0; done < n;) {
			done += pano_terminal_write(text + done, n - done);
			if (done < n) {
				k_msleep(10);   /* The screen has to catch up. */
			}
		}
	}
}

K_THREAD_DEFINE(show_text_thread, 2048, show_text, NULL, NULL, NULL, 7, 0, 0);

int main(void)
{
	static uint8_t data[1460];
	int listener;

	net_mgmt_init_event_callback(&address_callback, on_address, NET_EVENT_IPV4_DHCP_BOUND);
	net_mgmt_add_event_callback(&address_callback);
	net_mgmt_init_event_callback(&link_callback, on_link, NET_EVENT_IF_UP | NET_EVENT_IF_DOWN);
	net_mgmt_add_event_callback(&link_callback);
	printk("net: start\n");
	net_dhcpv4_start(net_if_get_default());

	listener = open_port(SOCK_STREAM, IPPROTO_TCP, ECHO_PORT);
	(void)zsock_listen(listener, 1);
	for (;;) {
		int s = zsock_accept(listener, NULL, NULL);
		ssize_t n;

		while ((n = zsock_recv(s, data, sizeof(data), 0)) > 0) {
			for (ssize_t sent = 0, more; sent < n; sent += more) {
				more = zsock_send(s, data + sent, n - sent, 0);
				if (more < 0) {
					break;
				}
			}
		}
		(void)zsock_close(s);
	}
}
