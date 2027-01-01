/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
#pragma once

#include "soc.h"

/* Byte offsets in a frame. Frames start 2 bytes into a word-aligned buffer, so that the IP header and
 * the UDP payload are word aligned.
 */
#define ETH_HEADER  14
#define IP_HEADER   20
#define UDP_HEADER  8
#define UDP_PAYLOAD (ETH_HEADER + IP_HEADER + UDP_HEADER)
#define MAX_FRAME   1514
#define FRAME_WORDS(payload) ((2 + UDP_PAYLOAD + (payload) + 3) / 4)

struct peer {
	uint8_t mac[6];
	uint16_t port;
	uint32_t ip;
};

extern uint8_t net_mac[6];
extern uint32_t net_ip;         /* 0 until an address is known */

void net_init(void);
void net_stop(void);
void net_poll(void);
bool net_link(void);

/* "buffer" holds the payload at 2 + UDP_PAYLOAD. The headers are filled in. */
size_t net_udp_build(uint32_t *buffer, const struct peer *to, uint16_t from_port, size_t size);
void net_send(const uint32_t *buffer, size_t frame_size);
