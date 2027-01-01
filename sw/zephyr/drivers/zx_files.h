/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Files for the ZX Spectrum: tapes and snapshots.
 */

#ifndef ZX_FILES_H_
#define ZX_FILES_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The Spectrum's memory; see rtl/machine/zx_core.sv */
#define ZX_BANK(n)  (0x20000 + (n) * 0x4000)
#define ZX_ROM(n)   (0x100000 + (n) * 0x4000)
#define ZX_ROM_SIZE 0x4000
#define ZX_START    0x108000
#define ZX_TAPE     0x140000
#define ZX_TAPE_MAX 0xC0000

/* Turns a .tap or .tzx file into the blocks of rtl/machine/zx_tape.sv, at "to" with room for "space" bytes.
 * Returns 0, -EINVAL for a damaged file, -ENOTSUP for a kind of block that it does not know, or -ENOSPC.
 */
int zx_read_tape(uint8_t *to, size_t space, const uint8_t *file, size_t size);

/* Puts a .sna, .z80 or .szx file into the Spectrum's memory, with a small program at ZX_START that sets the registers and
 * then goes on where the snapshot was made. big: the machine is a 128K, which can also take a snapshot of a 48K.
 * Returns 0, -EINVAL for a damaged file, or -ENOTSUP for another machine.
 */
int zx_read_snapshot(uint8_t *memory, int big, const uint8_t *file, size_t size);

#ifdef __cplusplus
}
#endif

#endif
