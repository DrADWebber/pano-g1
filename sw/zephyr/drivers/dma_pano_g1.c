/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#define DT_DRV_COMPAT pano_g1_dma

#include <pano/dma.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/sys_io.h>

#define DMA_SRC    0x00
#define DMA_DST    0x04
#define DMA_SIZE   0x08
#define DMA_STRIDE 0x0C
#define DMA_FILL   0x10
#define DMA_CTRL   0x14
#define DMA_STATUS 0x18
#define DMA_SUM    0x1C

#define STATUS_BUSY BIT(0)

struct dma_pano_config {
	mem_addr_t regs;
	struct k_mutex *lock;
};

void pano_dma_lock(const struct device *dev)
{
	const struct dma_pano_config *config = dev->config;

	(void)k_mutex_lock(config->lock, K_FOREVER);
}

void pano_dma_unlock(const struct device *dev)
{
	const struct dma_pano_config *config = dev->config;

	(void)k_mutex_unlock(config->lock);
}

/* A copy takes about 1 us for each 100 bytes. For a frame, that is less than switching to another thread. */
void pano_dma_run(const struct device *dev, const struct pano_dma_job *job)
{
	const struct dma_pano_config *config = dev->config;

	sys_write32(job->src, config->regs + DMA_SRC);
	sys_write32(job->dst, config->regs + DMA_DST);
	sys_write32((uint32_t)job->rows << 16 | job->width, config->regs + DMA_SIZE);
	sys_write32((uint32_t)(uint16_t)job->dst_stride << 16 | (uint16_t)job->src_stride, config->regs + DMA_STRIDE);
	sys_write32(job->pattern, config->regs + DMA_FILL);
	sys_write32(job->flags, config->regs + DMA_CTRL);
	while ((sys_read32(config->regs + DMA_STATUS) & STATUS_BUSY) != 0) {
	}
}

uint32_t pano_dma_sum(const struct device *dev)
{
	const struct dma_pano_config *config = dev->config;

	return sys_read32(config->regs + DMA_SUM);
}

#define DMA_PANO_DEFINE(n)                                                                         \
	static K_MUTEX_DEFINE(lock_##n);                                                           \
	static const struct dma_pano_config config_##n = {                                         \
		.regs = DT_INST_REG_ADDR(n),                                                       \
		.lock = &lock_##n,                                                                 \
	};                                                                                         \
	DEVICE_DT_INST_DEFINE(n, NULL, NULL, NULL, &config_##n, PRE_KERNEL_1,                      \
			      CONFIG_KERNEL_INIT_PRIORITY_DEVICE, NULL);

DT_INST_FOREACH_STATUS_OKAY(DMA_PANO_DEFINE)
