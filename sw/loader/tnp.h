/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
#pragma once

#include "net.h"

#define TNP_PORT 8321

void tnp_receive(const struct peer *from, const uint8_t *p, size_t n);
