/* Self-checking RV32I test. Writes 1 to TOHOST on success; on failure writes
 * (source line << 1) | 1, where the line is the failing CHECK/BTAKEN/BNOT. */
#define TOHOST 0x10002000

#define CHECK(reg, expected) \
    li t4, expected; li t3, __LINE__; bne reg, t4, fail

#define BTAKEN(insn, r1, r2) \
    li t3, __LINE__; insn r1, r2, 1f; j fail; 1:

#define BNOT(insn, r1, r2) \
    li t3, __LINE__; insn r1, r2, 1f; j 2f; 1: j fail; 2:

    .text
    .globl _start
_start:
    /* ---- U-type: LUI, AUIPC ---- */
    lui   a0, 0x12345
    CHECK(a0, 0x12345000)
    lui   a0, 0xFFFFF
    CHECK(a0, 0xFFFFF000)
    auipc a0, 0
    auipc a1, 0
    sub   a2, a1, a0
    CHECK(a2, 4)

    /* ---- I-type ALU ---- */
    li    a0, 10
    addi  a1, a0, 5
    CHECK(a1, 15)
    addi  a1, a0, -20
    CHECK(a1, -10)
    slti  a1, a0, 11
    CHECK(a1, 1)
    slti  a1, a0, 10
    CHECK(a1, 0)
    li    a0, -1
    slti  a1, a0, 0
    CHECK(a1, 1)
    sltiu a1, a0, 0
    CHECK(a1, 0)
    sltiu a1, zero, 1
    CHECK(a1, 1)
    li    a0, 0xF0F0
    xori  a1, a0, 0xFF
    CHECK(a1, 0xF00F)
    ori   a1, a0, 0x0F
    CHECK(a1, 0xF0FF)
    andi  a1, a0, 0xFF
    CHECK(a1, 0xF0)
    xori  a1, a0, -1
    CHECK(a1, 0xFFFF0F0F)
    li    a0, 1
    slli  a1, a0, 31
    CHECK(a1, 0x80000000)
    srli  a1, a1, 31
    CHECK(a1, 1)
    li    a0, 0x80000000
    srai  a1, a0, 4
    CHECK(a1, 0xF8000000)
    srli  a1, a0, 4
    CHECK(a1, 0x08000000)
    slli  a1, a0, 1
    CHECK(a1, 0)
    srai  a1, a0, 31
    CHECK(a1, -1)

    /* ---- R-type ---- */
    li    a0, 7
    li    a1, 3
    add   a2, a0, a1
    CHECK(a2, 10)
    sub   a2, a0, a1
    CHECK(a2, 4)
    sub   a2, a1, a0
    CHECK(a2, -4)
    sll   a2, a0, a1
    CHECK(a2, 56)
    slt   a2, a1, a0
    CHECK(a2, 1)
    slt   a2, a0, a1
    CHECK(a2, 0)
    li    a0, -1
    sltu  a2, a1, a0
    CHECK(a2, 1)
    sltu  a2, a0, a1
    CHECK(a2, 0)
    slt   a2, a0, a1
    CHECK(a2, 1)
    li    a0, 0xFF00
    li    a1, 0x0FF0
    xor   a2, a0, a1
    CHECK(a2, 0xF0F0)
    or    a2, a0, a1
    CHECK(a2, 0xFFF0)
    and   a2, a0, a1
    CHECK(a2, 0x0F00)
    li    a0, 0x80000000
    li    a1, 36
    srl   a2, a0, a1
    CHECK(a2, 0x08000000)
    sra   a2, a0, a1
    CHECK(a2, 0xF8000000)

    /* ---- x0 is hard-wired to zero ---- */
    addi  zero, zero, 5
    add   a0, zero, zero
    CHECK(a0, 0)
    lui   zero, 0x12345
    add   a0, zero, zero
    CHECK(a0, 0)

    /* ---- loads ---- */
    li    s0, 0x2000
    li    a0, 0x80F1F2F3
    sw    a0, 0(s0)
    lw    a1, 0(s0)
    CHECK(a1, 0x80F1F2F3)
    lb    a1, 0(s0)
    CHECK(a1, 0xFFFFFFF3)
    lb    a1, 2(s0)
    CHECK(a1, 0xFFFFFFF1)
    lb    a1, 3(s0)
    CHECK(a1, 0xFFFFFF80)
    lbu   a1, 3(s0)
    CHECK(a1, 0x80)
    lbu   a1, 1(s0)
    CHECK(a1, 0xF2)
    lh    a1, 0(s0)
    CHECK(a1, 0xFFFFF2F3)
    lh    a1, 2(s0)
    CHECK(a1, 0xFFFF80F1)
    lhu   a1, 2(s0)
    CHECK(a1, 0x80F1)
    lhu   a1, 0(s0)
    CHECK(a1, 0xF2F3)

    /* ---- stores: byte, half, word, negative offset ---- */
    sw    zero, 4(s0)
    li    a0, 0xAB
    sb    a0, 4(s0)
    li    a0, 0xCD
    sb    a0, 6(s0)
    lw    a1, 4(s0)
    CHECK(a1, 0x00CD00AB)
    li    a0, 0x1234
    sh    a0, 6(s0)
    lw    a1, 4(s0)
    CHECK(a1, 0x123400AB)
    li    a0, 0x5678
    sh    a0, 4(s0)
    lw    a1, 4(s0)
    CHECK(a1, 0x12345678)
    li    a0, 0x1EE7C0DE
    addi  s1, s0, 8
    sw    a0, -4(s1)
    lw    a1, 4(s0)
    CHECK(a1, 0x1EE7C0DE)

    /* ---- B-type: every branch, taken and not taken ---- */
    li    a2, 1
    li    a3, -1
    li    a4, 5
    li    a5, 5
    li    a6, 6
    BTAKEN(beq,  a4, a5)
    BNOT(beq,    a4, a6)
    BTAKEN(bne,  a4, a6)
    BNOT(bne,    a4, a5)
    BTAKEN(blt,  a3, a2)
    BNOT(blt,    a2, a3)
    BNOT(blt,    a4, a5)
    BTAKEN(bge,  a2, a3)
    BTAKEN(bge,  a4, a5)
    BNOT(bge,    a3, a2)
    BTAKEN(bltu, a2, a3)
    BNOT(bltu,   a3, a2)
    BNOT(bltu,   a4, a5)
    BTAKEN(bgeu, a3, a2)
    BTAKEN(bgeu, a4, a5)
    BNOT(bgeu,   a2, a3)
    li    a0, 0
    li    a1, 10
loop1:
    addi  a0, a0, 1
    bne   a0, a1, loop1
    CHECK(a0, 10)

    /* ---- J-type and JALR ---- */
    li    t3, __LINE__
    auipc a1, 0
    jal   a0, 1f
    j     fail
1:  sub   a2, a0, a1
    CHECK(a2, 8)
    li    t3, __LINE__
    auipc a3, 0
    addi  a1, a3, 16
    jalr  a0, 0(a1)
    j     fail
    sub   a2, a0, a3
    CHECK(a2, 12)
    li    t3, __LINE__
    auipc a3, 0
    addi  a1, a3, 17
    jalr  a0, 0(a1)
    j     fail
    sub   a2, a0, a3
    CHECK(a2, 12)
    li    t3, __LINE__
    auipc a3, 0
    addi  a1, a3, 8
    jalr  a0, 8(a1)
    j     fail
    sub   a2, a0, a3
    CHECK(a2, 12)
    li    t3, __LINE__
    jal   ra, func
    CHECK(a0, 42)
    j     calls_done
func:
    li    a0, 42
    jalr  zero, 0(ra)
calls_done:

    j     pass

pass:
    li    t3, 1
    li    t5, TOHOST
    sw    t3, 0(t5)
hang_pass:
    j     hang_pass
fail:
    slli  t3, t3, 1
    ori   t3, t3, 1
    li    t5, TOHOST
    sw    t3, 0(t5)
hang_fail:
    j     hang_fail
