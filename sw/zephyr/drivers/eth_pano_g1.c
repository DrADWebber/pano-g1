/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Ethernet MAC of the Pano G1. See "Sending and receiving frames" in docs/spec/README.md.
 *
 * The MAC has two receive buffers and one transmit buffer, and the CPU copies the frames. A thread does
 * that for received frames, so that the interrupt, which the UART shares, stays short.
 */

#define DT_DRV_COMPAT pano_g1_eth

#include <zephyr/logging/log.h>
LOG_MODULE_REGISTER(eth_pano_g1, CONFIG_ETHERNET_LOG_LEVEL);

#include <pano/dma.h>
#include <zephyr/device.h>
#include <zephyr/irq.h>
#include <zephyr/kernel.h>
#include <zephyr/net/ethernet.h>
#include <zephyr/net/net_if.h>
#include <zephyr/net/net_pkt.h>
#include <zephyr/net/phy.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/sys_io.h>

#define ETH_CTRL   0x00
#define ETH_STATUS 0x04
#define ETH_RXLEN  0x08
#define ETH_RXFREE 0x0C
#define ETH_TXLEN  0x10
#define ETH_MACLO  0x14
#define ETH_MACHI  0x18

#define CTRL_RXEN    BIT(0)
#define CTRL_PROMISC BIT(1)
#define CTRL_RXIE    BIT(2)
#define CTRL_TXIE    BIT(3)

#define STATUS_RXVALID BIT(2)
#define STATUS_TXBUSY  BIT(3)
#define STATUS_RXINDEX BIT(4)

#define RX_BUFFER_SIZE 0x800
#define FRAME_OFFSET   2                /* of a frame in its buffer, so that the IP header is aligned */
#define FRAME_MIN      14
#define FRAME_MAX      1514
#define FRAME_TIME     K_MSEC(2)        /* longest frame at 10 Mbit/s */
#define TX_TIMEOUT     K_MSEC(20)
#define RX_ALLOC_TIME  K_MSEC(20)

struct eth_pano_config {
	mm_reg_t base;
	const struct device *engine;
	uintptr_t rx_buffers;
	uintptr_t tx_buffer;
	const struct device *phy;
	struct net_eth_mac_config mac;
	void (*connect_irq)(void);
};

struct eth_pano_data {
	struct net_if *iface;
	struct k_spinlock ctrl_lock;
	struct k_mutex tx_lock;
	struct k_sem tx_idle;
	struct k_sem rx_ready;
	uint8_t mac[NET_ETH_ADDR_LEN];
	struct k_thread rx_thread;

	K_KERNEL_STACK_MEMBER(rx_stack, CONFIG_ETH_PANO_G1_RX_STACK_SIZE);
};

static void change_ctrl(const struct device *dev, uint32_t clear, uint32_t set)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	K_SPINLOCK(&data->ctrl_lock) {
		sys_write32((sys_read32(config->base + ETH_CTRL) & ~clear) | set, config->base + ETH_CTRL);
	}
}

/* Both interrupts last as long as their cause, so each is off until its thread has dealt with it. */
static void eth_pano_isr(const struct device *dev)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;
	uint32_t ctrl = sys_read32(config->base + ETH_CTRL);
	uint32_t status = sys_read32(config->base + ETH_STATUS);

	if ((ctrl & CTRL_RXIE) != 0 && (status & STATUS_RXVALID) != 0) {
		change_ctrl(dev, CTRL_RXIE, 0);
		k_sem_give(&data->rx_ready);
	}
	if ((ctrl & CTRL_TXIE) != 0 && (status & STATUS_TXBUSY) == 0) {
		change_ctrl(dev, CTRL_TXIE, 0);
		k_sem_give(&data->tx_idle);
	}
}

#ifdef CONFIG_ETH_PANO_G1_ENGINE

static void engine_copy(const struct eth_pano_config *config, uintptr_t dst, uintptr_t src, size_t len, uint32_t flags)
{
	if (len != 0) {
		pano_dma_run(config->engine, &(struct pano_dma_job){
			.src = src,
			.dst = dst,
			.width = (uint16_t)len,
			.rows = 1,
			.flags = PANO_DMA_COPY | flags,
		});
	}
}

/* Checksums. A sum is of 16-bit words as the CPU reads them, so the two bytes of each are swapped. That works,
 * because a carry out of either byte goes into the other one. To take a word away, add its complement.
 */

#define HEAD_MAX (FRAME_MIN + 60 + 20)	/* longest headers up to the end of a checksum */

static uint32_t sum_words(const uint8_t *p, size_t len)
{
	uint32_t sum = 0;

	for (; len != 0; len -= 2, p += 2) {
		sum += *(const uint16_t *)p;
	}
	return sum;
}

static uint16_t fold(uint32_t sum)
{
	sum = (sum & 0xFFFF) + (sum >> 16);
	return (uint16_t)(sum + (sum >> 16));
}

static size_t ip_header_len(const uint8_t *head, size_t len)
{
	size_t header = 4 * (head[FRAME_MIN] & 15);

	return len >= FRAME_MIN + 20 && sys_get_be16(head + 12) == NET_ETH_PTYPE_IP && header >= 20 &&
	       FRAME_MIN + header <= len ? header : 0;
}

/* Where the frame has the checksum of its protocol, or 0 if the stack deals with that itself */
static size_t find_checksum(const uint8_t *head, size_t len, size_t header)
{
	const uint8_t *ip = head + FRAME_MIN;
	size_t total = sys_get_be16(ip + 2);
	size_t offset;

	switch (ip[9]) {
	case NET_IPPROTO_ICMP:
		offset = 2;
		break;
	case NET_IPPROTO_UDP:
		offset = 6;
		break;
	case NET_IPPROTO_TCP:
		offset = 16;
		break;
	default:
		return 0;
	}
	/* Nor can we check a part of a packet, or one with a wrong length. */
	if ((sys_get_be16(ip + 6) & 0x3FFF) != 0 || total > len - FRAME_MIN || total < header + offset + 2) {
		return 0;
	}
	return FRAME_MIN + header + offset;
}

/* Turns the sum of a frame into that of its protocol. The sum of the IP header must be 0 or taken away. */
static uint32_t protocol_sum(const uint8_t *head, size_t header, uint32_t sum)
{
	const uint8_t *ip = head + FRAME_MIN;

	sum += 7 * 0xFFFF - sum_words(head, FRAME_MIN);
	if (ip[9] != NET_IPPROTO_ICMP) {
		sum += sum_words(ip + 12, 8) + ((uint32_t)ip[9] << 8) +
		       sys_cpu_to_be16((uint16_t)(sys_get_be16(ip + 2) - header));
	}
	return sum;
}

/* The first buffer of a received packet holds all headers. */
static bool checksums_ok(const struct net_pkt *pkt, size_t len, uint32_t sum)
{
	const uint8_t *head = pkt->frags->data;
	size_t header = ip_header_len(head, len);
	size_t where;
	size_t end;

	if (header == 0) {
		return true;
	}
	if (fold(sum_words(head + FRAME_MIN, header)) != 0xFFFF) {
		return false;
	}
	where = find_checksum(head, len, header);
	if (where == 0 || (head[FRAME_MIN + 9] == NET_IPPROTO_UDP && *(const uint16_t *)(head + where) == 0)) {
		return true;	/* UDP without a checksum is allowed */
	}
	/* Short frames are padded. The padding does not count, whatever it is. */
	end = FRAME_MIN + sys_get_be16(head + FRAME_MIN + 2);
	if (end != len) {
		size_t at = 0;

		for (const struct net_buf *frag = pkt->frags; frag != NULL; at += frag->len, frag = frag->frags) {
			for (size_t i = MAX(at, end); i < at + frag->len; i++) {
				sum += 0xFFFF - ((uint32_t)frag->data[i - at] << (8 * (i & 1)));
			}
		}
	}
	return fold(protocol_sum(head, header, sum)) == 0xFFFF;
}

/* Changes 16 bits of the frame in the transmit buffer, which takes only whole words. */
static void patch_frame(const struct eth_pano_config *config, uint8_t *head, size_t at, uint16_t value)
{
	size_t word = ROUND_DOWN(at + FRAME_OFFSET, 4);

	*(uint16_t *)(head + at) = value;
	sys_write32(sys_get_le32(head + word - FRAME_OFFSET), config->tx_buffer + word);
}

/* The checksum fields can hold anything before this. */
static void write_checksums(const struct eth_pano_config *config, const struct net_pkt *pkt, size_t len, uint32_t sum)
{
	uint8_t head[HEAD_MAX] __aligned(4);
	size_t header, where;
	uint32_t ip_sum;

	(void)net_buf_linearize(head, sizeof(head), pkt->frags, 0, sizeof(head));
	header = ip_header_len(head, len);
	if (header == 0) {
		return;
	}
	ip_sum = sum_words(head + FRAME_MIN, header);
	where = find_checksum(head, len, header);
	if (where != 0) {
		uint16_t folded;

		sum += 30 * 0xFFFF - ip_sum;
		sum += 0xFFFF - *(const uint16_t *)(head + where);
		folded = fold(protocol_sum(head, header, sum));
		/* 0 would mean that there is no checksum. */
		patch_frame(config, head, where, folded == 0xFFFF ? 0xFFFF : (uint16_t)~folded);
	}
	ip_sum += 0xFFFF - *(const uint16_t *)(head + FRAME_MIN + 10);
	patch_frame(config, head, FRAME_MIN + 10, (uint16_t)~fold(ip_sum));
}

static void send_frame(const struct device *dev, const struct net_pkt *pkt, size_t len)
{
	const struct eth_pano_config *config = dev->config;
	uintptr_t dst = config->tx_buffer + FRAME_OFFSET;
	uint32_t flags = PANO_DMA_CLEAR_SUM;
	uint32_t sum;

	pano_dma_lock(config->engine);
	for (const struct net_buf *frag = pkt->frags; frag != NULL; frag = frag->frags) {
		engine_copy(config, dst, (uintptr_t)frag->data, frag->len, flags);
		dst += frag->len;
		flags = frag->len != 0 ? 0 : flags;
	}
	sum = pano_dma_sum(config->engine);
	pano_dma_unlock(config->engine);
	write_checksums(config, pkt, len, sum);
}

/* False if the frame is damaged. The packet has enough room. */
static bool fetch_frame(const struct device *dev, const struct net_pkt *pkt, uintptr_t src, size_t len)
{
	const struct eth_pano_config *config = dev->config;
	uint32_t flags = PANO_DMA_CLEAR_SUM;
	size_t left = len;
	uint32_t sum;

	pano_dma_lock(config->engine);
	for (struct net_buf *frag = pkt->frags; frag != NULL && left != 0; frag = frag->frags) {
		size_t part = MIN(left, net_buf_tailroom(frag));

		engine_copy(config, (uintptr_t)net_buf_add(frag, part), src, part, flags);
		src += part;
		left -= part;
		flags = 0;
	}
	sum = pano_dma_sum(config->engine);
	pano_dma_unlock(config->engine);
	return left == 0 && checksums_ok(pkt, len, sum);
}

#endif /* CONFIG_ETH_PANO_G1_ENGINE */

/* Sending */

static bool tx_busy(const struct eth_pano_config *config)
{
	return (sys_read32(config->base + ETH_STATUS) & STATUS_TXBUSY) != 0;
}

#ifndef CONFIG_ETH_PANO_G1_ENGINE
/* The transmit buffer takes only whole words. The fragments of a packet can begin and end anywhere. */
static void copy_to_mac(uintptr_t buffer, const struct net_pkt *pkt)
{
	uint32_t word = 0;
	uint32_t filled = FRAME_OFFSET;

	for (const struct net_buf *frag = pkt->frags; frag != NULL; frag = frag->frags) {
		const uint8_t *p = frag->data;
		const uint8_t *end = p + frag->len;

		while (p != end) {
			if (filled == 0 && IS_ALIGNED(p, 4)) {
				for (; end - p >= 4; p += 4, buffer += 4) {
					sys_write32(*(const uint32_t *)p, buffer);
				}
				if (p == end) {
					break;
				}
			}
			word |= (uint32_t)*p++ << (8 * filled);
			if (++filled == 4) {
				sys_write32(word, buffer);
				buffer += 4;
				word = 0;
				filled = 0;
			}
		}
	}
	if (filled != 0) {
		sys_write32(word, buffer);
	}
}

#endif

static int eth_pano_send(const struct device *dev, struct net_pkt *pkt)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;
	size_t len = net_pkt_get_len(pkt);
	int ret = 0;

	if (len < FRAME_MIN || len > FRAME_MAX) {
		return -EMSGSIZE;
	}

	k_mutex_lock(&data->tx_lock, K_FOREVER);
	if (tx_busy(config)) {
		k_sem_reset(&data->tx_idle);
		change_ctrl(dev, 0, CTRL_TXIE);
		ret = k_sem_take(&data->tx_idle, TX_TIMEOUT);
	}
	if (ret == 0) {
#ifdef CONFIG_ETH_PANO_G1_ENGINE
		send_frame(dev, pkt, len);
#else
		copy_to_mac(config->tx_buffer, pkt);
#endif
		sys_write32(len, config->base + ETH_TXLEN);
	} else {
		LOG_ERR("the transmitter is stuck");
		change_ctrl(dev, CTRL_TXIE, 0);
		ret = -EIO;
	}
	k_mutex_unlock(&data->tx_lock);
	return ret;
}

/* Receiving */

static void receive_frame(const struct device *dev, uint32_t status)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;
	size_t len = sys_read32(config->base + ETH_RXLEN);
	uintptr_t buffer = config->rx_buffers + ((status & STATUS_RXINDEX) != 0 ? RX_BUFFER_SIZE : 0);
	struct net_pkt *pkt;
	bool good = true;

	pkt = net_pkt_rx_alloc_with_buffer(data->iface, len, NET_AF_UNSPEC, 0, RX_ALLOC_TIME);
	if (pkt != NULL) {
#ifdef CONFIG_ETH_PANO_G1_ENGINE
		good = fetch_frame(dev, pkt, buffer + FRAME_OFFSET, len);
#else
		good = net_pkt_write(pkt, (const void *)(buffer + FRAME_OFFSET), len) == 0;
#endif
	}
	sys_write32(0, config->base + ETH_RXFREE);

	if (pkt == NULL) {
		LOG_WRN_RATELIMIT("no memory for a frame of %zu bytes", len);
	} else if (!good || net_recv_data(data->iface, pkt) < 0) {
		net_pkt_unref(pkt);
	}
}

static void rx_thread(void *p1, void *p2, void *p3)
{
	const struct device *dev = p1;
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	ARG_UNUSED(p2);
	ARG_UNUSED(p3);

	for (;;) {
		uint32_t status;

		k_sem_take(&data->rx_ready, K_FOREVER);
		while (((status = sys_read32(config->base + ETH_STATUS)) & STATUS_RXVALID) != 0) {
			receive_frame(dev, status);
		}
		change_ctrl(dev, 0, CTRL_RXIE);
	}
}

/* Control */

/* The MAC wants the address and the filter to stay the same while it receives. */
static void pause_receiver(const struct device *dev)
{
	change_ctrl(dev, CTRL_RXEN, 0);
	k_sleep(FRAME_TIME);
}

static void write_mac(const struct device *dev)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	sys_write32(sys_get_be32(&data->mac[2]), config->base + ETH_MACLO);
	sys_write32(sys_get_be16(&data->mac[0]), config->base + ETH_MACHI);
}

static int eth_pano_start(const struct device *dev, struct net_if *iface)
{
	ARG_UNUSED(iface);
	change_ctrl(dev, 0, CTRL_RXEN | CTRL_RXIE);
	return 0;
}

static int eth_pano_stop(const struct device *dev, struct net_if *iface)
{
	ARG_UNUSED(iface);
	pause_receiver(dev);
	return 0;
}

static enum ethernet_hw_caps eth_pano_capabilities(const struct device *dev, struct net_if *iface)
{
	ARG_UNUSED(dev);
	ARG_UNUSED(iface);
	return ETHERNET_LINK_10BASE | ETHERNET_LINK_100BASE |
	       (IS_ENABLED(CONFIG_ETH_PANO_G1_ENGINE) ?
			(ETHERNET_HW_TX_CHKSUM_OFFLOAD | ETHERNET_HW_RX_CHKSUM_OFFLOAD) : 0) |
	       (IS_ENABLED(CONFIG_NET_PROMISCUOUS_MODE) ? ETHERNET_PROMISC_MODE : 0);
}

static int eth_pano_set_config(const struct device *dev, struct net_if *iface, enum ethernet_config_type type,
			       const struct ethernet_config *config)
{
	const struct eth_pano_config *cfg = dev->config;
	struct eth_pano_data *data = dev->data;
	uint32_t running = sys_read32(cfg->base + ETH_CTRL) & CTRL_RXEN;

	switch (type) {
	case ETHERNET_CONFIG_TYPE_MAC_ADDRESS:
		pause_receiver(dev);
		memcpy(data->mac, config->mac_address.addr, sizeof(data->mac));
		write_mac(dev);
		change_ctrl(dev, 0, running);
		return net_if_set_link_addr(iface, data->mac, sizeof(data->mac), NET_LINK_ETHERNET);
#ifdef CONFIG_NET_PROMISCUOUS_MODE
	case ETHERNET_CONFIG_TYPE_PROMISC_MODE:
		pause_receiver(dev);
		change_ctrl(dev, CTRL_PROMISC, running | (config->promisc_mode ? CTRL_PROMISC : 0));
		return 0;
#endif
	default:
		return -ENOTSUP;
	}
}

#ifdef CONFIG_ETH_PANO_G1_ENGINE
static int eth_pano_get_config(const struct device *dev, struct net_if *iface, enum ethernet_config_type type,
			       struct ethernet_config *config)
{
	ARG_UNUSED(dev);
	ARG_UNUSED(iface);
	if (type != ETHERNET_CONFIG_TYPE_TX_CHECKSUM_SUPPORT && type != ETHERNET_CONFIG_TYPE_RX_CHECKSUM_SUPPORT) {
		return -ENOTSUP;
	}
	config->chksum_support = ETHERNET_CHECKSUM_SUPPORT_IPV4_HEADER | ETHERNET_CHECKSUM_SUPPORT_IPV4_ICMP |
				 ETHERNET_CHECKSUM_SUPPORT_TCP | ETHERNET_CHECKSUM_SUPPORT_UDP;
	return 0;
}
#endif

static const struct device *eth_pano_get_phy(const struct device *dev, struct net_if *iface)
{
	const struct eth_pano_config *config = dev->config;

	ARG_UNUSED(iface);
	return config->phy;
}

static void link_changed(const struct device *phy, struct phy_link_state *state, void *iface)
{
	ARG_UNUSED(phy);
	net_eth_carrier_set(iface, state->is_up);
}

/* The address that the loader left in the MAC, or else the one in the devicetree, or else a random one */
static void choose_mac(const struct device *dev)
{
	static const struct net_eth_mac_config random = {.type = NET_ETH_MAC_RANDOM};
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	sys_put_be32(sys_read32(config->base + ETH_MACLO), &data->mac[2]);
	sys_put_be16((uint16_t)sys_read32(config->base + ETH_MACHI), &data->mac[0]);
	if (!net_eth_is_addr_valid((struct net_eth_addr *)data->mac) &&
	    net_eth_mac_load(&config->mac, data->mac) != 0) {
		(void)net_eth_mac_load(&random, data->mac);
	}
	write_mac(dev);
}

static void eth_pano_iface_init(struct net_if *iface)
{
	const struct device *dev = net_if_get_device(iface);
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	data->iface = iface;
	ethernet_init(iface);
	(void)net_if_set_link_addr(iface, data->mac, sizeof(data->mac), NET_LINK_ETHERNET);
	net_if_carrier_off(iface);
	k_thread_create(&data->rx_thread, data->rx_stack, K_KERNEL_STACK_SIZEOF(data->rx_stack), rx_thread,
			(void *)dev, NULL, NULL, K_PRIO_COOP(CONFIG_ETH_PANO_G1_RX_PRIORITY), 0, K_NO_WAIT);
	k_thread_name_set(&data->rx_thread, "eth_rx");
	config->connect_irq();

	if (device_is_ready(config->phy)) {
		(void)phy_link_callback_set(config->phy, link_changed, iface);
	} else {
		LOG_ERR("no PHY");
	}
}

static int eth_pano_init(const struct device *dev)
{
	const struct eth_pano_config *config = dev->config;
	struct eth_pano_data *data = dev->data;

	k_mutex_init(&data->tx_lock);
	k_sem_init(&data->tx_idle, 0, 1);
	k_sem_init(&data->rx_ready, 0, 1);

	/* The loader may have left frames behind. */
	sys_write32(0, config->base + ETH_CTRL);
	k_sleep(FRAME_TIME);
	while ((sys_read32(config->base + ETH_STATUS) & STATUS_RXVALID) != 0) {
		sys_write32(0, config->base + ETH_RXFREE);
	}
	choose_mac(dev);
	return 0;
}

static const struct ethernet_api eth_pano_api = {
	.iface_api.init = eth_pano_iface_init,
	.start = eth_pano_start,
	.stop = eth_pano_stop,
	.get_capabilities = eth_pano_capabilities,
	.set_config = eth_pano_set_config,
#ifdef CONFIG_ETH_PANO_G1_ENGINE
	.get_config = eth_pano_get_config,
#endif
	.get_phy = eth_pano_get_phy,
	.send = eth_pano_send,
};

#define ETH_PANO_DEFINE(n)                                                                         \
	static void eth_pano_connect_irq_##n(void)                                                 \
	{                                                                                          \
		IRQ_CONNECT(DT_INST_IRQN(n), 0, eth_pano_isr, DEVICE_DT_INST_GET(n), 0);           \
		irq_enable(DT_INST_IRQN(n));                                                       \
	}                                                                                          \
	static struct eth_pano_data eth_pano_data_##n;                                             \
	static const struct eth_pano_config eth_pano_config_##n = {                                \
		.base = DT_INST_REG_ADDR_BY_NAME(n, control),                                      \
		.engine = DEVICE_DT_GET_OR_NULL(DT_INST_PHANDLE(n, copy_engine)),                  \
		.rx_buffers = DT_INST_REG_ADDR_BY_NAME(n, rx),                                     \
		.tx_buffer = DT_INST_REG_ADDR_BY_NAME(n, tx),                                      \
		.phy = DEVICE_DT_GET(DT_INST_PHANDLE(n, phy_handle)),                              \
		.mac = NET_ETH_MAC_DT_INST_CONFIG_INIT(n),                                         \
		.connect_irq = eth_pano_connect_irq_##n,                                           \
	};                                                                                         \
	ETH_NET_DEVICE_DT_INST_DEFINE(n, eth_pano_init, NULL, &eth_pano_data_##n,                  \
				      &eth_pano_config_##n, CONFIG_ETH_INIT_PRIORITY,              \
				      &eth_pano_api, NET_ETH_MTU);

DT_INST_FOREACH_STATUS_OKAY(ETH_PANO_DEFINE)
