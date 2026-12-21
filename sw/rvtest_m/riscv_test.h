// Machine-mode test environment for the official riscv-tests rv32mi suite
// (stretch goal C: CSRs, traps, interrupts). It follows riscv-tests/env/p
// (trap_vector, mtvec_handler, pass/fail through ECALL) for a core that has
// machine mode only: no S or U mode, no PMP, no delegation. The trap handler
// reports through TOHOST (0x1000_2000) like our other tests: 1 = pass,
// (TESTNUM << 1) | 1 = fail. The rv32ui tests keep sw/rvtest, which has no
// CSRs at all, so they still run on the single-cycle core.
#ifndef RISCV_TEST_H
#define RISCV_TEST_H

// Constants from riscv-tests/env/encoding.h (BSD licence) used by the tests
#define CAUSE_MISALIGNED_FETCH    0x0
#define CAUSE_FETCH_ACCESS        0x1
#define CAUSE_ILLEGAL_INSTRUCTION 0x2
#define CAUSE_BREAKPOINT          0x3
#define CAUSE_MISALIGNED_LOAD     0x4
#define CAUSE_LOAD_ACCESS         0x5
#define CAUSE_MISALIGNED_STORE    0x6
#define CAUSE_STORE_ACCESS        0x7
#define CAUSE_USER_ECALL          0x8
#define CAUSE_SUPERVISOR_ECALL    0x9
#define CAUSE_MACHINE_ECALL       0xb
#define MSTATUS_SIE  0x00000002
#define MSTATUS_MIE  0x00000008
#define MSTATUS_SPIE 0x00000020
#define MSTATUS_MPIE 0x00000080
#define MSTATUS_SPP  0x00000100
#define MSTATUS_VS   0x00000600
#define MSTATUS_MPP  0x00001800
#define MSTATUS_FS   0x00006000
#define MSTATUS_XS   0x00018000
#define MSTATUS_MPRV 0x00020000
#define MSTATUS_SUM  0x00040000
#define MSTATUS_MXR  0x00080000
#define MSTATUS_TVM  0x00100000
#define MSTATUS_TW   0x00200000
#define MSTATUS_TSR  0x00400000
#define SSTATUS_SIE  MSTATUS_SIE
#define SSTATUS_SPIE MSTATUS_SPIE
#define SSTATUS_SPP  MSTATUS_SPP
#define SSTATUS_FS   MSTATUS_FS
#define SSTATUS_SUM  MSTATUS_SUM
#define SSTATUS_MXR  MSTATUS_MXR
#define MIP_SSIP (1 << 1)
#define MIP_MSIP (1 << 3)
#define MIP_STIP (1 << 5)
#define MIP_MTIP (1 << 7)
#define MIP_SEIP (1 << 9)
#define MIP_MEIP (1 << 11)
#define PRV_U 0
#define PRV_S 1
#define PRV_M 3
#define MCONTROL_LOAD    (1 << 0)
#define MCONTROL_STORE   (1 << 1)
#define MCONTROL_EXECUTE (1 << 2)
#define MCONTROL_U       (1 << 3)
#define MCONTROL_S       (1 << 4)
#define MCONTROL_M       (1 << 6)

#define TOHOST_ADDR 0x10002000
#define TESTNUM gp

#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U RVTEST_RV32U
#define RVTEST_RV32M .macro init; .endm
#define RVTEST_RV64M RVTEST_RV32M
// Tests shared with the S-mode suite define __MACHINE_MODE and run in M mode.
#define RVTEST_RV32S RVTEST_RV32M
#define RVTEST_RV64S RVTEST_RV32M

#define RVTEST_CODE_BEGIN                                               \
        .section .text.init;                                            \
        .align  6;                                                      \
        .weak mtvec_handler;                                            \
        .globl _start;                                                  \
_start:                                                                 \
        j reset_vector;                                                 \
        .align 2;                                                       \
trap_vector:                                                            \
        /* ECALL = the test reports pass/fail */                        \
        csrr t5, mcause;                                                \
        li t6, CAUSE_MACHINE_ECALL;                                     \
        beq t5, t6, write_tohost;                                       \
        /* the test's own handler, if it has one */                     \
        la t5, mtvec_handler;                                           \
        beqz t5, other_exception;                                       \
        jr t5;                                                          \
other_exception:                                                        \
        ori TESTNUM, TESTNUM, 1337;                                     \
write_tohost:                                                           \
        li t5, TOHOST_ADDR;                                             \
        sw TESTNUM, 0(t5);                                              \
        j write_tohost;                                                 \
reset_vector:                                                           \
        li TESTNUM, 0;                                                  \
        csrwi mie, 0;                                                   \
        la t0, trap_vector;                                             \
        csrw mtvec, t0;                                                 \
        csrwi mstatus, 0;                                               \
        init;                                                           \
        la t0, 1f;                                                      \
        csrw mepc, t0;                                                  \
        csrr a0, mhartid;                                               \
        mret;                                                           \
1:

#define RVTEST_CODE_END unimp

#define RVTEST_PASS                                                     \
        fence;                                                          \
        li TESTNUM, 1;                                                  \
        li a7, 93;                                                      \
        li a0, 0;                                                       \
        ecall

#define RVTEST_FAIL                                                     \
        fence;                                                          \
1:      beqz TESTNUM, 1b;                                               \
        sll TESTNUM, TESTNUM, 1;                                        \
        or TESTNUM, TESTNUM, 1;                                         \
        li a7, 93;                                                      \
        addi a0, TESTNUM, 0;                                            \
        ecall

#define EXTRA_DATA
#define RVTEST_DATA_BEGIN EXTRA_DATA .align 4; .global begin_signature; begin_signature:
#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
