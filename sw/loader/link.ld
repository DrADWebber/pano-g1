/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * There is no .data section: the ROM image is not copied, so initialized variables must be const.
 */

ENTRY(_start)

MEMORY {
  rom (rx)  : ORIGIN = 0x10000000, LENGTH = 8K
  ram (rw)  : ORIGIN = 0x00003000, LENGTH = 4K
}

SECTIONS {
  .text : {
    *(.text.start)
    *(.text .text.*)
    *(.rodata .rodata.* .srodata .srodata.*)
    . = ALIGN(4);
  } > rom

  .data : {
    *(.data .data.* .sdata .sdata.*)
  } > ram
  ASSERT(SIZEOF(.data) == 0, "initialized variables are not supported")

  .noinit (NOLOAD) : {
    *(.noinit)
  } > ram

  .bss (NOLOAD) : ALIGN(4) {
    _bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    _bss_end = .;
  } > ram

  _stack_top = ORIGIN(ram) + LENGTH(ram);
  ASSERT(_stack_top - _bss_end >= 1024, "less than 1 KB is left for the stack")
}
