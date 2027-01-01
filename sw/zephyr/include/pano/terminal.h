/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#ifndef PANO_TERMINAL_H_
#define PANO_TERMINAL_H_

#include <stddef.h>
#include <stdint.h>

/* Text for the monitor only. The console and the log get there by themselves. This never waits, so text is
 * lost if CONFIG_PANO_TERMINAL_BUFFER_SIZE is not enough. Returns how much there was room for.
 */
size_t pano_terminal_write(const uint8_t *text, size_t size);

#endif
