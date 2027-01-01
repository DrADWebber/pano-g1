/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
/* The CPU starts at BASE, so .text.init must come first. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS
{
  . = BASE;
  .text.init : { *(.text.init) }
  . = ALIGN(0x1000);
  .tohost : { *(.tohost) }
  . = ALIGN(0x1000);
  .text : { *(.text) }
  .data : { *(.data) }
  .bss : { *(.bss) }
  _end = .;
}
