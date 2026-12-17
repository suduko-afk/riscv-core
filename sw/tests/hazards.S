# Directed pipeline-hazard test. Every check sits right next to the hazard
# it tests, with no NOPs, so each forwarding path, the load-use stall and the
# branch/jump flush must all work. It is ordinary RV32I code, so it also
# runs on the single-cycle core. Reports 1 = pass, (line << 1) | 1 = fail.

#define CHECK(reg, value) li t6, value; beq reg, t6, 1f; li a0, (__LINE__ << 1) | 1; j report; 1:

    .text
    .globl _start
_start:
    lui  s0, 0x2                    # s0 = 0x2000, scratch memory

    # ---- ALU -> ALU forwarding ----
    addi x1, x0, 5
    addi x2, x1, 1                  # x1 from MEM (distance 1)
    add  x3, x1, x2                 # x1 from WB (2), x2 from MEM (1)
    add  x4, x1, x3                 # x1 via register file (3), x3 from MEM (1)
    CHECK(x2, 6)
    CHECK(x3, 11)
    CHECK(x4, 16)

    # ---- both stages hold the same register: the newest value must win ----
    addi x5, x0, 1
    addi x5, x0, 2
    addi x6, x5, 0
    CHECK(x6, 2)

    # ---- x0 is never forwarded ----
    addi x0, x0, 7
    addi x7, x0, 0
    CHECK(x7, 0)

    # ---- load-use: rs1, rs2, store data, branch ----
    sw   x4, 0(s0)
    lw   x9, 0(s0)
    addi x10, x9, 1                 # rs1 needs the load: 1-cycle stall
    CHECK(x10, 17)
    lw   x11, 0(s0)
    add  x12, x0, x11               # rs2 needs the load
    CHECK(x12, 16)
    lw   x13, 0(s0)
    sw   x13, 4(s0)                 # store data needs the load
    lw   x14, 4(s0)
    CHECK(x14, 16)
    lw   x15, 0(s0)
    beq  x15, x4, 2f                # branch compares the loaded value
    li   a0, (__LINE__ << 1) | 1
    j    report
2:
    lw   x16, 0(s0)
    lw   x17, 0(s0)                 # load after load, then use both
    add  x18, x16, x17
    CHECK(x18, 32)

    # ---- forwarding into stores (data and address) ----
    addi x19, x0, 99
    sw   x19, 8(s0)                 # store data from MEM
    lw   x20, 8(s0)
    CHECK(x20, 99)
    addi x21, s0, 12
    sw   x19, 0(x21)                # store address from MEM
    lw   x22, 12(s0)
    CHECK(x22, 99)

    # ---- branches on just-computed values ----
    addi x23, x0, 3
    addi x24, x0, 3
    beq  x23, x24, 3f               # both operands forwarded
    li   a0, (__LINE__ << 1) | 1
    j    report
3:
    bne  x23, x24, bad              # not taken: next instructions must run
    addi x25, x0, 1
    CHECK(x25, 1)

    # ---- taken branch / JAL / JALR flush the 2 instructions behind them ----
    li   x26, 0
    beq  x0, x0, 4f
    addi x26, x26, 1                # must not run
    addi x26, x26, 2                # must not run
4:  CHECK(x26, 0)
    jal  x27, 5f
after_jal:
    addi x26, x26, 4                # must not run
    addi x26, x26, 8                # must not run
5:  CHECK(x26, 0)
    la   x28, after_jal
    beq  x27, x28, 6f               # link register = address after the jal
    li   a0, (__LINE__ << 1) | 1
    j    report
6:
    la   x29, 7f
    jalr x30, 0(x29)                # jump base forwarded from MEM
    addi x26, x26, 16               # must not run
    addi x26, x26, 32               # must not run
7:  CHECK(x26, 0)
    la   x29, 8f
    sw   x29, 16(s0)
    lw   x31, 16(s0)
    jalr x0, 0(x31)                 # load-use into a jump
    addi x26, x26, 64               # must not run
8:  CHECK(x26, 0)

    # ---- tight loop: sum 10..1 ----
    li   x5, 0
    li   x6, 10
9:  add  x5, x5, x6
    addi x6, x6, -1
    bne  x6, x0, 9b
    CHECK(x5, 55)

    li   a0, 1
    j    report
bad:
    li   a0, (__LINE__ << 1) | 1
report:
    lui  t0, 0x10002
    sw   a0, 0(t0)
10: j    10b
