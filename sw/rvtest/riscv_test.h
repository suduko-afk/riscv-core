// Test environment for the official riscv-tests (isa/rv32ui) on our cores.
// Replaces riscv-tests/env/p: no CSRs, no traps, no ECALL. A test reports
// through TOHOST (0x1000_2000) like our own tests: 1 = pass,
// (TESTNUM << 1) | 1 = fail, where TESTNUM is the failing test case number.
#ifndef RISCV_TEST_H
#define RISCV_TEST_H

#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U RVTEST_RV32U
#define TESTNUM gp

#define RVTEST_CODE_BEGIN \
    .section .text.init;  \
    .align 6;             \
    .globl _start;        \
_start:                   \
    init;

#define RVTEST_CODE_END   \
1:  j 1b;

#define TOHOST_ADDR 0x10002000

#define RVTEST_PASS       \
    fence;                \
    li a0, 1;             \
    li t0, TOHOST_ADDR;   \
    sw a0, 0(t0);         \
1:  j 1b;

#define RVTEST_FAIL       \
    fence;                \
    slli a0, TESTNUM, 1;  \
    ori a0, a0, 1;        \
    li t0, TOHOST_ADDR;   \
    sw a0, 0(t0);         \
1:  j 1b;

#define EXTRA_DATA
#define RVTEST_DATA_BEGIN EXTRA_DATA .align 4; .global begin_signature; begin_signature:
#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
