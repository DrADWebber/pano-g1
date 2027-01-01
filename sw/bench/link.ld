/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */
/* CODE and DATA are the addresses of the memories to use: 0 or 0x80000000. */
ENTRY(_start)
SECTIONS
{
  . = CODE;
  .text : { *(.text.start) *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) *(.data .data.* .sdata .sdata.*) }
  . = (CODE == DATA) ? ALIGN(16) : DATA + 0x100;
  .bss (NOLOAD) : { _bss_start = .; *(.bss .bss.* .sbss .sbss.* COMMON) . = ALIGN(16); _bss_end = .; . += 2048; _stack_top = .; }
}
