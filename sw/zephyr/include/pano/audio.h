/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Sound through the Pano G1's codec, for the headphones and the speaker.
 */

#ifndef PANO_AUDIO_H_
#define PANO_AUDIO_H_

#include <stddef.h>
#include <stdint.h>
#include <zephyr/device.h>
#include <zephyr/kernel.h>

/* Samples a second: 25 MHz / 512, rounded */
#define PANO_AUDIO_RATE 48828

enum pano_audio_source {
	PANO_AUDIO_SAMPLES,             /* from pano_audio_write() */
	PANO_AUDIO_MACHINE,             /* from the emulated machine */
};

/* Turns the sound on, or changes its source. The first time takes 0.1 s, in which the codec gets ready. */
int pano_audio_start(const struct device *dev, enum pano_audio_source source);

/* Turns it off, and the codec too. */
int pano_audio_stop(const struct device *dev);

/* Plays samples, each with 16 bits for the left and 16 for the right. Waits until all are in the buffer, which holds
 * 10 ms. Returns how many it has taken, which are fewer after the timeout, or an error.
 */
int pano_audio_write(const struct device *dev, const int16_t (*samples)[2], size_t count, k_timeout_t timeout);

/* From 0, which is silent, to 100. It is 50 at first. */
int pano_audio_set_volume(const struct device *dev, unsigned int percent);

/* Whether the buffer has run empty since the last call */
bool pano_audio_ran_empty(const struct device *dev);

#endif
