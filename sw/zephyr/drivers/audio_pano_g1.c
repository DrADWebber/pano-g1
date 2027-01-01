/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Driver for the sound output (rtl/soc/apb_audio.sv) and its WM8750 codec.
 */

#define DT_DRV_COMPAT pano_g1_audio

#include <errno.h>
#include <pano/audio.h>
#include <zephyr/drivers/i2c.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/sys_io.h>

#include "i2c_bitbang.h"

#define CTRL   0x0
#define STATUS 0x4
#define DATA   0x8
#define I2C    0xC

#define CTRL_PLAY    BIT(0)
#define CTRL_MACHINE BIT(1)
#define STATUS_LEVEL 0x3FF
#define STATUS_EMPTY BIT(16)
#define I2C_SCL      BIT(0)
#define I2C_SDA      BIT(1)
#define I2C_SDA_IN   BIT(9)

#define BUFFER_SAMPLES 512

/* The codec: 7 bits for the register and 9 for its value */
#define CODEC_ADDRESS 0x1A

#define LOUT1      2
#define ROUT1      3
#define DAC_CTRL   5
#define FORMAT     7
#define RATE       8
#define RESET      15
#define ADDITIONAL 24
#define POWER1     25
#define POWER2     26
#define LEFT_MIX   34
#define RIGHT_MIX  37
#define LOUT2      40
#define ROUT2      41

#define DAC_CTRL_MUTE     BIT(3)
#define FORMAT_I2S_16     0x002
#define RATE_256          0x000         /* 256 master clocks for each sample */
#define ADDITIONAL_BRIDGE BIT(4)        /* the speaker is between the outputs 2, so the right one is inverted */
#define POWER1_FAST       0x1C0         /* the reference voltage: quickly, and then with less current */
#define POWER1_ON         0x0C0
#define POWER2_ON         0x1F8         /* both DACs and all four outputs */
#define MIX_DAC           0x150         /* only the DAC of the same side */
#define VOLUME_BOTH       BIT(8)        /* left and right change together */
#define VOLUME_0_DB       0x79

#define SETTLE_MS 100

struct audio_pano_config {
	mem_addr_t regs;
};

struct audio_pano_data {
	struct k_mutex lock;
	struct i2c_bitbang i2c;
	uint8_t lines;
	uint8_t volume;
	bool on;
};

static void set_line(const struct device *dev, uint8_t line, int state)
{
	const struct audio_pano_config *config = dev->config;
	struct audio_pano_data *data = dev->data;

	WRITE_BIT(data->lines, LOG2(line), state);
	sys_write32(data->lines, config->regs + I2C);
}

static void set_scl(void *context, int state)
{
	set_line(context, I2C_SCL, state);
}

static void set_sda(void *context, int state)
{
	set_line(context, I2C_SDA, state);
}

static int get_sda(void *context)
{
	const struct device *dev = context;
	const struct audio_pano_config *config = dev->config;

	return (sys_read32(config->regs + I2C) & I2C_SDA_IN) != 0;
}

static const struct i2c_bitbang_io i2c_io = {
	.set_scl = set_scl,
	.set_sda = set_sda,
	.get_sda = get_sda,
};

static int codec_write(const struct device *dev, uint8_t reg, uint16_t value)
{
	struct audio_pano_data *data = dev->data;
	uint8_t bytes[] = {reg << 1 | value >> 8, value};
	struct i2c_msg msg = {.buf = bytes, .len = sizeof(bytes), .flags = I2C_MSG_WRITE | I2C_MSG_STOP};

	return i2c_bitbang_transfer(&data->i2c, &msg, 1, CODEC_ADDRESS);
}

struct codec_setting {
	uint8_t reg;
	uint16_t value;
};

static int codec_write_all(const struct device *dev, const struct codec_setting *settings, size_t count)
{
	int ret = 0;

	for (size_t i = 0; i < count && ret == 0; i++) {
		ret = codec_write(dev, settings[i].reg, settings[i].value);
	}
	return ret;
}

/* 1 dB for each 2 percent. The codec mutes its outputs below 0x30. */
static int codec_set_volume(const struct device *dev)
{
	const struct audio_pano_data *data = dev->data;
	uint16_t level = data->volume == 0 ? 0 : VOLUME_0_DB - (100 - data->volume) / 2;
	const struct codec_setting settings[] = {
		{LOUT1, level}, {ROUT1, VOLUME_BOTH | level}, {LOUT2, level}, {ROUT2, VOLUME_BOTH | level},
	};

	return codec_write_all(dev, settings, ARRAY_SIZE(settings));
}

static int codec_on(const struct device *dev)
{
	static const struct codec_setting before[] = {
		{RESET, 0},
		{POWER1, POWER1_FAST},
	};
	static const struct codec_setting after[] = {
		{POWER1, POWER1_ON},
		{FORMAT, FORMAT_I2S_16},
		{RATE, RATE_256},
		{ADDITIONAL, ADDITIONAL_BRIDGE},
		{LEFT_MIX, MIX_DAC},
		{RIGHT_MIX, MIX_DAC},
		{POWER2, POWER2_ON},
	};
	int ret = codec_write_all(dev, before, ARRAY_SIZE(before));

	if (ret == 0) {
		k_msleep(SETTLE_MS);
		ret = codec_write_all(dev, after, ARRAY_SIZE(after));
	}
	if (ret == 0) {
		ret = codec_set_volume(dev);
	}
	return ret == 0 ? codec_write(dev, DAC_CTRL, 0) : ret;
}

int pano_audio_start(const struct device *dev, enum pano_audio_source source)
{
	struct audio_pano_data *data = dev->data;
	int ret = 0;

	k_mutex_lock(&data->lock, K_FOREVER);
	if (!data->on) {
		ret = codec_on(dev);
		data->on = ret == 0;
	}
	if (ret == 0) {
		const struct audio_pano_config *config = dev->config;

		sys_write32(CTRL_PLAY | (source == PANO_AUDIO_MACHINE ? CTRL_MACHINE : 0), config->regs + CTRL);
	}
	k_mutex_unlock(&data->lock);
	return ret;
}

int pano_audio_stop(const struct device *dev)
{
	static const struct codec_setting off[] = {
		{DAC_CTRL, DAC_CTRL_MUTE},
		{POWER2, 0},
		{POWER1, 0},
	};
	const struct audio_pano_config *config = dev->config;
	struct audio_pano_data *data = dev->data;
	int ret = 0;

	k_mutex_lock(&data->lock, K_FOREVER);
	if (data->on) {
		ret = codec_write_all(dev, off, ARRAY_SIZE(off));
		data->on = false;
	}
	sys_write32(0, config->regs + CTRL);
	k_mutex_unlock(&data->lock);
	return ret;
}

int pano_audio_write(const struct device *dev, const int16_t (*samples)[2], size_t count, k_timeout_t timeout)
{
	const struct audio_pano_config *config = dev->config;
	const k_timepoint_t end = sys_timepoint_calc(timeout);
	size_t done = 0;

	if (sys_read32(config->regs + CTRL) != CTRL_PLAY) {
		return -EIO;
	}
	while (true) {
		size_t room = BUFFER_SAMPLES - (sys_read32(config->regs + STATUS) & STATUS_LEVEL);

		for (; room > 0 && done < count; room--, done++) {
			sys_write32((uint32_t)(uint16_t)samples[done][1] << 16 | (uint16_t)samples[done][0],
				    config->regs + DATA);
		}
		if (done == count || sys_timepoint_expired(end)) {
			return done;
		}
		/* A fifth of the buffer */
		k_msleep(2);
	}
}

int pano_audio_set_volume(const struct device *dev, unsigned int percent)
{
	struct audio_pano_data *data = dev->data;
	int ret = 0;

	if (percent > 100) {
		return -EINVAL;
	}
	k_mutex_lock(&data->lock, K_FOREVER);
	data->volume = percent;
	if (data->on) {
		ret = codec_set_volume(dev);
	}
	k_mutex_unlock(&data->lock);
	return ret;
}

bool pano_audio_ran_empty(const struct device *dev)
{
	const struct audio_pano_config *config = dev->config;

	if (!(sys_read32(config->regs + STATUS) & STATUS_EMPTY)) {
		return false;
	}
	sys_write32(STATUS_EMPTY, config->regs + STATUS);
	return true;
}

static int audio_pano_init(const struct device *dev)
{
	struct audio_pano_data *data = dev->data;

	k_mutex_init(&data->lock);
	i2c_bitbang_init(&data->i2c, &i2c_io, (void *)dev);
	return i2c_bitbang_configure(&data->i2c, I2C_MODE_CONTROLLER | I2C_SPEED_SET(I2C_SPEED_STANDARD));
}

#define AUDIO_PANO_DEFINE(n)                                                                       \
	static const struct audio_pano_config config_##n = {                                       \
		.regs = DT_INST_REG_ADDR(n),                                                       \
	};                                                                                         \
	static struct audio_pano_data data_##n = {                                                 \
		.lines = I2C_SCL | I2C_SDA,                                                        \
		.volume = 50,                                                                      \
	};                                                                                         \
	DEVICE_DT_INST_DEFINE(n, audio_pano_init, NULL, &data_##n, &config_##n, POST_KERNEL,       \
			      CONFIG_KERNEL_INIT_PRIORITY_DEVICE, NULL);

DT_INST_FOREACH_STATUS_OKAY(AUDIO_PANO_DEFINE)
