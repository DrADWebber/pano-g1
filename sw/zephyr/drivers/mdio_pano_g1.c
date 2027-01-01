/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * MDIO for the Pano G1, bit by bit through one register.
 */

#define DT_DRV_COMPAT pano_g1_mdio

#include <zephyr/device.h>
#include <zephyr/drivers/mdio.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/sys_io.h>

#define MDC BIT(0)
#define OUT BIT(1)
#define OE  BIT(2)
#define IN  BIT(3)

#define OP_WRITE 0x5            /* start bits 01, then the operation */
#define OP_READ  0x6

struct mdio_pano_config {
	mm_reg_t reg;
};

struct mdio_pano_data {
	struct k_mutex lock;
};

/* The line belongs to the PHY unless "drive" is set. The PHY needs 400 ns for a clock period and answers
 * within 222 ns. Each register access takes at least 120 ns, so there are extra reads to use up time.
 */
static uint32_t mdio_bit(mm_reg_t reg, uint32_t bit, bool drive)
{
	uint32_t out = (drive ? OE : 0) | (bit ? OUT : 0);
	uint32_t in;

	sys_write32(out, reg);
	(void)sys_read32(reg);
	in = (sys_read32(reg) & IN) ? 1 : 0;
	sys_write32(out | MDC, reg);
	(void)sys_read32(reg);
	return in;
}

static void mdio_send(mm_reg_t reg, uint32_t value, int bits)
{
	while (bits-- > 0) {
		mdio_bit(reg, value >> bits & 1, true);
	}
}

static int mdio_pano_read(const struct device *dev, uint8_t prtad, uint8_t regad, uint16_t *data)
{
	const struct mdio_pano_config *config = dev->config;
	struct mdio_pano_data *priv = dev->data;
	uint32_t value = 0;

	k_mutex_lock(&priv->lock, K_FOREVER);
	mdio_send(config->reg, UINT32_MAX, 32);
	mdio_send(config->reg, OP_READ << 10 | prtad << 5 | regad, 14);
	for (int i = 0; i < 18; i++) {  /* two bits to turn the line around, then 16 of data */
		value = value << 1 | mdio_bit(config->reg, 1, false);
	}
	k_mutex_unlock(&priv->lock);

	/* A PHY that is there drives the second turnaround bit to 0. */
	if ((value & BIT(16)) != 0) {
		return -EIO;
	}
	*data = (uint16_t)value;
	return 0;
}

static int mdio_pano_write(const struct device *dev, uint8_t prtad, uint8_t regad, uint16_t data)
{
	const struct mdio_pano_config *config = dev->config;
	struct mdio_pano_data *priv = dev->data;

	k_mutex_lock(&priv->lock, K_FOREVER);
	mdio_send(config->reg, UINT32_MAX, 32);
	mdio_send(config->reg, OP_WRITE << 28 | prtad << 23 | regad << 18 | 2 << 16 | data, 32);
	mdio_bit(config->reg, 1, false);
	k_mutex_unlock(&priv->lock);
	return 0;
}

static int mdio_pano_init(const struct device *dev)
{
	struct mdio_pano_data *priv = dev->data;

	return k_mutex_init(&priv->lock);
}

static DEVICE_API(mdio, mdio_pano_api) = {
	.read = mdio_pano_read,
	.write = mdio_pano_write,
};

#define MDIO_PANO_DEFINE(n)                                                                        \
	static struct mdio_pano_data mdio_pano_data_##n;                                           \
	static const struct mdio_pano_config mdio_pano_config_##n = {                              \
		.reg = DT_INST_REG_ADDR(n),                                                        \
	};                                                                                         \
	DEVICE_DT_INST_DEFINE(n, mdio_pano_init, NULL, &mdio_pano_data_##n, &mdio_pano_config_##n, \
			      POST_KERNEL, CONFIG_MDIO_INIT_PRIORITY, &mdio_pano_api);

DT_INST_FOREACH_STATUS_OKAY(MDIO_PANO_DEFINE)
