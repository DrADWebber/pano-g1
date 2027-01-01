/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Loader entry. The code runs from ROM and its data is in the top 4 KB of the block RAM. A reset leaves RAM as it was, which .noinit relies on.
 */

	.section .text.start, "ax"
	.globl _start
_start:
	csrw	mie, zero
	la	t0, trap
	csrw	mtvec, t0
	la	sp, _stack_top
	la	t0, _bss_start
	la	t1, _bss_end
1:	sw	zero, 0(t0)
	addi	t0, t0, 4
	bltu	t0, t1, 1b
	j	main

/* No exception is expected. The watchdog reset brings back the loader. */
	.balign 4
trap:
	j	restart
