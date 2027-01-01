# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
#
# Every fence that a compiler or operating system emits. Hazard3 traps on fences whose reserved
# fields are not zero, which stops the official fence and fence_i tests part of the way through.

#include "riscv_test.h"
#include "test_macros.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

  TEST_CASE( 2, a4, 0x5a5, \
    li a4, 0x5a5; \
    fence; fence iorw, iorw; fence rw, rw; fence r, r; fence w, w; \
    fence r, rw; fence rw, w; fence i, o; fence o, i; fence io, io; )

  TEST_CASE( 3, a4, 0x123, li a4, 0x123; fence.tso; )

  # Self-modifying code: the new instruction must run after fence.i.
  la a0, patch
  lw a1, insn
  sw a1, 0(a0)
  fence.i
  TEST_CASE( 4, a3, 222, li a3, 0; .align 2; patch: addi a3, a3, 111; )

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  .align 2
insn:
  addi a3, a3, 222
RVTEST_DATA_END
