/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * A minimal IPv4 stack: ARP and ping replies, a DHCP client and UDP. Every reply goes back to the
 * address that the request came from, so there is no ARP table and no routing.
 */

#include "net.h"
#include "tnp.h"

#define BROADCAST_IP 0xFFFFFFFFu

#define TYPE_IP    0x0800
#define TYPE_ARP   0x0806
#define PROTO_ICMP 1
#define PROTO_UDP  17

#define SMALL_PAYLOAD 548       /* the largest DHCP message that every server accepts */

#define DHCP_CLIENT 68
#define DHCP_SERVER 67
#define DHCP_COOKIE 0x63825363u
#define DHCP_OPTIONS 240

enum { DISCOVER = 1, OFFER, REQUEST, DECLINE, DHCP_ACK, DHCP_NAK };

#define PHY_POLL_MS    100
#define PHY_TRIES      20       /* before assuming that there is a link */
#define PHY_CONTROL    0
#define PHY_STATUS     1
#define PHY_ID         2

#define DHCP_RETRY_MS  2000
#define DHCP_TRIES     4        /* before using a link-local address */
#define MAX_RENEW_S    150      /* keeps the time arithmetic within 32 bits */

uint8_t net_mac[6];
uint32_t net_ip;

static uint32_t small[FRAME_WORDS(SMALL_PAYLOAD)];      /* everything except flash replies */

static struct {
	uint32_t xid;
	uint32_t server;
	uint32_t offered;
	uint64_t next;          /* when to send again */
	uint8_t tries;
	bool requesting;
	bool bound;
	bool seen_link;
} dhcp;

static struct {
	uint64_t next;          /* when to look again */
	uint8_t address;
	uint8_t tries;
	bool found;
	bool link;
} phy;

/* One bit on the management bus. The line belongs to the PHY unless "drive" is set. The PHY needs 400 ns
 * for a clock period and answers within 222 ns. Each register access takes at least 120 ns.
 */
static uint32_t mdio_bit(uint32_t bit, bool drive)
{
	uint32_t out = (drive ? 4u : 0u) | bit << 1;
	uint32_t in;

	ETH_MDIO = out;
	(void)ETH_MDIO;
	in = ETH_MDIO >> 3 & 1;
	ETH_MDIO = out | 1;
	(void)ETH_MDIO;
	return in;
}

static void mdio_send(uint32_t value, int bits)
{
	while (bits--) {
		mdio_bit(value >> bits & 1, true);
	}
}

static uint32_t mdio_read(uint32_t address, uint32_t reg)
{
	uint32_t value = 0;

	mdio_send(0xFFFFFFFF, 32);
	mdio_send(0x6u << 10 | address << 5 | reg, 14);
	for (int i = 0; i < 18; i++) {          /* two bits to turn the line around, then 16 of data */
		value = value << 1 | mdio_bit(1, false);
	}
	return value & 0xFFFF;                  /* all ones if nobody answers */
}

static void mdio_write(uint32_t address, uint32_t reg, uint32_t value)
{
	mdio_send(0xFFFFFFFF, 32);
	mdio_send(0x5u << 28 | address << 23 | reg << 18 | 2u << 16 | value, 32);
	mdio_bit(1, false);
}

static bool phy_find(void)
{
	for (uint32_t i = 1; i <= 32; i++) {    /* the G1's PHY is normally 1 */
		uint32_t address = i & 31;
		uint32_t id = mdio_read(address, PHY_ID);
		uint32_t control;

		if (id == 0xFFFF || id == 0) {
			continue;
		}
		phy.address = (uint8_t)address;
		/* Pins that float at reset can leave it powered down or isolated. */
		control = mdio_read(address, PHY_CONTROL);
		if (control & 0x0C00) {
			mdio_write(address, PHY_CONTROL, (control & ~0x0C00u) | 0x1200);
		}
		return true;
	}
	return false;
}

static void phy_poll(void)
{
	if (!(ETH_STATUS & ETH_READY) || now() < phy.next) {
		return;
	}
	if (!phy.found) {
		phy.found = phy_find();
	}
	if (phy.found && phy.address <= 31) {
		phy.link = mdio_read(phy.address, PHY_STATUS) >> 2 & 1;
	} else if (!phy.found && ++phy.tries == PHY_TRIES) {
		/* Better to try the network anyway than to be out of reach. */
		print("no phy\n");
		phy.found = true;
		phy.address = 0xFF;
		phy.link = true;
	}
	phy.next = after_ms(PHY_POLL_MS);
}

static uint16_t fold(uint32_t sum)
{
	sum = (sum & 0xFFFF) + (sum >> 16);
	sum = (sum & 0xFFFF) + (sum >> 16);
	return (uint16_t)sum;
}

/* Adds up big-endian 16-bit numbers. p must be word aligned. The sum can be done in little-endian order
 * and swapped at the end.
 */
static uint32_t sum16(uint32_t sum, const uint8_t *p, size_t n)
{
	typedef uint32_t __attribute__((may_alias)) word;
	uint32_t swapped = 0;

	for (; n >= 4; n -= 4, p += 4) {
		uint32_t v = *(const word *)p;

		swapped += (v & 0xFFFF) + (v >> 16);
	}
	if (n & 2) {
		swapped += (uint32_t)p[1] << 8 | p[0];
		p += 2;
	}
	if (n & 1) {
		swapped += p[0];
	}
	swapped = fold(swapped);
	return sum + ((swapped & 0xFF) << 8 | swapped >> 8);
}

/* The UDP checksum also covers the addresses, protocol and length. */
static uint16_t udp_sum(const uint8_t *ip, size_t size)
{
	return fold(sum16(PROTO_UDP + size, ip + 12, 8 + size));
}

void net_send(const uint32_t *buffer, size_t frame_size)
{
	volatile uint32_t *out = (volatile uint32_t *)ETH_TXBUF;
	uint64_t limit = after_ms(10);

	/* Without a clock from the PHY the transmitter never finishes. */
	while (ETH_STATUS & ETH_TX_BUSY) {
		if (now() > limit) {
			return;
		}
	}
	for (size_t n = (2 + frame_size + 3) / 4; n; n--) {
		*out++ = *buffer++;
	}
	ETH_TXLEN = frame_size;
}

static uint8_t *build_eth(uint32_t *buffer, const uint8_t *to, uint16_t type)
{
	uint8_t *f = (uint8_t *)buffer + 2;

	memcpy(f, to, 6);
	memcpy(f + 6, net_mac, 6);
	put16(f + 12, type);
	return f + ETH_HEADER;
}

static void build_ip(uint32_t *buffer, const struct peer *to, uint8_t proto, size_t size)
{
	uint8_t *ip = build_eth(buffer, to->mac, TYPE_IP);

	put32(ip, 0x45000000u | (IP_HEADER + size));
	put32(ip + 4, 0x4000);                  /* do not fragment */
	put32(ip + 8, 64u << 24 | (uint32_t)proto << 16);
	put32(ip + 12, net_ip);
	put32(ip + 16, to->ip);
	put16(ip + 10, (uint16_t)~fold(sum16(0, ip, IP_HEADER)));
}

size_t net_udp_build(uint32_t *buffer, const struct peer *to, uint16_t from_port, size_t size)
{
	uint8_t *ip = (uint8_t *)buffer + 2 + ETH_HEADER;
	uint8_t *udp = ip + IP_HEADER;
	uint16_t sum;

	size += UDP_HEADER;
	build_ip(buffer, to, PROTO_UDP, size);
	put16(udp, from_port);
	put16(udp + 2, to->port);
	put16(udp + 4, size);
	put16(udp + 6, 0);
	sum = (uint16_t)~udp_sum(ip, size);
	/* cppcheck-suppress knownConditionTrueFalse ; it can be 0, which UDP sends as 0xFFFF */
	put16(udp + 6, sum ? sum : 0xFFFF);
	return ETH_HEADER + IP_HEADER + size;
}

static void send_arp(uint16_t op, const uint8_t *to_mac, uint32_t to_ip)
{
	uint8_t *arp = build_eth(small, to_mac, TYPE_ARP);

	put32(arp, 0x00010800);
	put32(arp + 4, 0x06040000u | op);
	memcpy(arp + 8, net_mac, 6);
	put32(arp + 14, net_ip);
	memcpy(arp + 18, to_mac, 6);
	put32(arp + 24, to_ip);
	net_send(small, ETH_HEADER + 28);
}

static void set_ip(uint32_t ip)
{
	static const uint8_t everyone[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

	if (ip != net_ip) {
		net_ip = ip;
		print("address ");
		print_ip(ip);
		print("\n");
	}
	send_arp(1, everyone, ip);      /* tell the network */
}

static uint8_t *add_option(uint8_t *p, uint8_t code, uint32_t value)
{
	p[0] = code;
	p[1] = 4;
	put32(p + 2, value);
	return p + 6;
}

static void dhcp_send(void)
{
	static const struct peer server = {
		{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF}, DHCP_SERVER, BROADCAST_IP};
	uint8_t *m = (uint8_t *)small + 2 + UDP_PAYLOAD;
	uint8_t *p = m + DHCP_OPTIONS;
	uint32_t old_ip = net_ip;

	memset(m, 0, 300);
	put32(m, 0x01010600);
	put32(m + 4, dhcp.xid);
	put16(m + 10, 0x8000);          /* ask for broadcast replies: we have no address yet */
	memcpy(m + 28, net_mac, 6);
	put32(m + 236, DHCP_COOKIE);
	*p++ = 53;
	*p++ = 1;
	*p++ = dhcp.requesting ? REQUEST : DISCOVER;
	if (dhcp.requesting) {
		p = add_option(p, 50, dhcp.offered);
		p = add_option(p, 54, dhcp.server);
	}
	memcpy(p, "\x0C\x07pano-g1\x37\x01\x01\xFF", 13);      /* host name, options wanted, end */
	net_ip = 0;
	net_send(small, net_udp_build(small, &server, DHCP_CLIENT, 300));
	net_ip = old_ip;
}

/* Finds a DHCP option of at least "size" bytes, or returns NULL. */
static const uint8_t *find_option(const uint8_t *m, size_t n, uint8_t code, uint8_t size)
{
	size_t i = DHCP_OPTIONS;

	while (i + 2 <= n && m[i] != 255) {
		if (m[i] == 0) {
			i++;
			continue;
		}
		if (i + 2 + m[i + 1] > n) {
			break;
		}
		if (m[i] == code) {
			return m[i + 1] >= size ? m + i + 2 : NULL;
		}
		i += 2u + m[i + 1];
	}
	return NULL;
}

static void dhcp_receive(const uint8_t *m, size_t n)
{
	const uint8_t *type, *server;

	if (n < DHCP_OPTIONS || m[0] != 2 || get32(m + 4) != dhcp.xid ||
	    memcmp(m + 28, net_mac, 6) != 0 || get32(m + 236) != DHCP_COOKIE) {
		return;
	}
	type = find_option(m, n, 53, 1);
	server = find_option(m, n, 54, 4);
	if (!type || !server) {
		return;
	}
	if (*type == OFFER && !dhcp.requesting && get32(m + 16) != 0) {
		dhcp.offered = get32(m + 16);
		dhcp.server = get32(server);
		dhcp.requesting = true;
		dhcp.tries = 0;
		dhcp_send();
		dhcp.next = after_ms(DHCP_RETRY_MS);
	} else if (*type == DHCP_ACK && dhcp.requesting && get32(m + 16) == dhcp.offered) {
		/* Renew at half of the lease time or sooner. */
		const uint8_t *lease = find_option(m, n, 51, 4);
		uint32_t seconds = lease ? get32(lease) / 2 : MAX_RENEW_S;
		if (seconds > MAX_RENEW_S) {
			seconds = MAX_RENEW_S;
		} else if (seconds < 10) {
			seconds = 10;
		}
		dhcp.bound = true;
		dhcp.tries = 0;
		dhcp.next = after_ms(seconds * 1000);
		set_ip(dhcp.offered);
	} else if (*type == DHCP_NAK && dhcp.requesting) {
		dhcp.requesting = false;
		dhcp.bound = false;
		dhcp.next = 0;
	}
}

static void dhcp_poll(void)
{
	if (!net_link()) {
		dhcp.seen_link = false;
		return;
	}
	if (!dhcp.seen_link) {          /* the cable may now be in another network */
		dhcp.seen_link = true;
		dhcp.requesting = false;
		dhcp.tries = 0;
		dhcp.next = 0;
	}
	if (now() < dhcp.next) {
		return;
	}
	if (dhcp.tries >= DHCP_TRIES) {
		/* No answer. Start again, and use a link-local address until there is one. A bound address
		 * is kept, because losing it would cut off a flash session.
		 */
		dhcp.requesting = false;
		dhcp.tries = 0;
		if (!dhcp.bound) {
			set_ip(0xA9FE0000u | (uint32_t)(net_mac[4] % 254 + 1) << 8 | net_mac[5]);
		}
	}
	dhcp.tries++;
	dhcp_send();
	dhcp.next = after_ms(DHCP_RETRY_MS);
}

static void receive_arp(const uint8_t *arp, size_t n)
{
	if (n >= 28 && get32(arp) == 0x00010800 && get32(arp + 4) == 0x06040001 && net_ip != 0 &&
	    get32(arp + 24) == net_ip) {
		uint8_t mac[6];

		memcpy(mac, arp + 8, 6);
		send_arp(2, mac, get32(arp + 14));
	}
}

static void receive_ping(const struct peer *from, const uint8_t *icmp, size_t n)
{
	uint8_t *out = (uint8_t *)small + 2 + ETH_HEADER + IP_HEADER;

	if (n < 8 || n > SMALL_PAYLOAD || icmp[0] != 8 || fold(sum16(0, icmp, n)) != 0xFFFF) {
		return;
	}
	memcpy(out, icmp, n);
	put32(out, 0);
	put16(out + 2, (uint16_t)~fold(sum16(0, out, n)));
	build_ip(small, from, PROTO_ICMP, n);
	net_send(small, ETH_HEADER + IP_HEADER + n);
}

static void receive_ip(const uint8_t *frame, size_t n)
{
	const uint8_t *ip = frame + ETH_HEADER;
	const uint8_t *body = ip + IP_HEADER;
	struct peer from;
	uint32_t to;
	size_t size;

	n -= ETH_HEADER;
	/* No IP options and no fragments */
	if (n < IP_HEADER || ip[0] != 0x45 || (get16(ip + 6) & 0x3FFF) != 0 ||
	    fold(sum16(0, ip, IP_HEADER)) != 0xFFFF) {
		return;
	}
	size = get16(ip + 2);
	if (size < IP_HEADER || size > n) {
		return;
	}
	size -= IP_HEADER;
	to = get32(ip + 16);
	memcpy(from.mac, frame + 6, 6);
	from.ip = get32(ip + 12);

	if (ip[9] == PROTO_ICMP && to == net_ip && net_ip != 0) {
		receive_ping(&from, body, size);
	} else if (ip[9] == PROTO_UDP && size >= UDP_HEADER) {
		uint16_t port = get16(body + 2);
		uint16_t udp_size = get16(body + 4);

		if (udp_size < UDP_HEADER || udp_size > size ||
		    (get16(body + 6) != 0 && udp_sum(ip, udp_size) != 0xFFFF)) {
			return;
		}
		from.port = get16(body);
		body += UDP_HEADER;
		udp_size -= UDP_HEADER;
		if (port == DHCP_CLIENT && from.port == DHCP_SERVER) {
			dhcp_receive(body, udp_size);
		} else if (port == TNP_PORT && net_ip != 0 && (to == net_ip || to == BROADCAST_IP)) {
			tnp_receive(&from, body, udp_size);
		}
	}
}

bool net_link(void)
{
	return phy.link;
}

void net_init(void)
{
	net_ip = 0;
	dhcp.xid = get32(net_mac + 2) ^ MTIME_LO;
	ETH_MACLO = get32(net_mac + 2);
	ETH_MACHI = get16(net_mac);
	ETH_CTRL = 1;
}

/* Leaves the MAC idle and empty for Zephyr. */
void net_stop(void)
{
	uint64_t limit = after_ms(2);   /* a full frame at 10 Mbit/s takes 1.2 ms */

	ETH_CTRL = 0;
	while (now() < limit) {
	}
	while (ETH_STATUS & ETH_RX_VALID) {
		ETH_RXFREE = 0;
	}
}

void net_poll(void)
{
	uint32_t status = ETH_STATUS;

	if (status & ETH_RX_VALID) {
		/* Handled in place. The buffer is ordinary memory until it is freed. */
		const uint8_t *frame =
			(const uint8_t *)(ETH_RXBUF + (status & ETH_RX_INDEX ? 0x800u : 0u) + 2);
		size_t n = ETH_RXLEN;

		__asm__ volatile("" ::: "memory");
		if (get16(frame + 12) == TYPE_IP) {
			receive_ip(frame, n);
		} else if (get16(frame + 12) == TYPE_ARP) {
			receive_arp(frame + ETH_HEADER, n - ETH_HEADER);
		}
		__asm__ volatile("" ::: "memory");
		ETH_RXFREE = 0;
	}
	phy_poll();
	dhcp_poll();
}
