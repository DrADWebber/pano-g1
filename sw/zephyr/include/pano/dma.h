/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * The copy engine (rtl/soc/apb_dma.sv). Take the lock, run any number of jobs, and give it back soon:
 * received frames wait for it. Not for interrupts.
 */

#ifndef PANO_DMA_H_
#define PANO_DMA_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <zephyr/device.h>

#define PANO_DMA_COPY      BIT(0)
#define PANO_DMA_FILL      BIT(1)
#define PANO_DMA_CLEAR_SUM BIT(3)

/* Addresses are of the first byte in the SDRAM or the Ethernet buffers. */
struct pano_dma_job {
	uintptr_t src;          /* not for a fill */
	uintptr_t dst;
	uint16_t width;         /* bytes in each row, up to 65535 */
	uint16_t rows;
	int16_t src_stride;     /* from one row to the next */
	int16_t dst_stride;
	uint32_t pattern;       /* of a fill, for whole words */
	uint32_t flags;
};

void pano_dma_lock(const struct device *dev);
void pano_dma_unlock(const struct device *dev);

/* Returns when the job is done. */
void pano_dma_run(const struct device *dev, const struct pano_dma_job *job);

/* The sum of the 16-bit words that went from or to an Ethernet buffer */
uint32_t pano_dma_sum(const struct device *dev);

#endif
