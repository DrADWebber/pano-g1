/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Plays 440 Hz on the left side and 1000 Hz on the right one.
 */

#include <pano/audio.h>
#include <zephyr/kernel.h>

#define PART  240
#define PARTS 20

static const struct device *const audio = DEVICE_DT_GET(DT_NODELABEL(audio0));

/* A wave as a sum of the last two values: 2 cos(w) y1 - y2, where w is the angle between two samples */
struct wave {
	int32_t factor;         /* 2 cos(w), times 2^29 */
	int32_t y1, y2;         /* times 2^15 */
};

static int16_t next(struct wave *wave)
{
	int32_t y = (int32_t)(((int64_t)wave->factor * wave->y1 + (1 << 28)) >> 29) - wave->y2;

	wave->y2 = wave->y1;
	wave->y1 = y;
	return y >> 15;
}

int main(void)
{
	/* 8000 sin(w), and 0 before it */
	struct wave left = {1072021228, 14834413, 0}, right = {1064864335, 33639578, 0};
	static int16_t samples[PART][2];
	int ret = device_is_ready(audio) ? pano_audio_start(audio, PANO_AUDIO_SAMPLES) : -ENODEV;

	for (int part = 0; ret >= 0; part++) {
		for (int i = 0; i < PART; i++) {
			samples[i][0] = next(&left);
			samples[i][1] = next(&right);
		}
		ret = pano_audio_write(audio, samples, PART, K_FOREVER);
		if (part == PARTS) {
			printk(pano_audio_ran_empty(audio) ? "too slow\n" : "playing\n");
		}
	}
	printk("no sound: %d\n", ret);
	return 0;
}
