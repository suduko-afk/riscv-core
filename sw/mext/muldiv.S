# Directed test for the M extension (multiply/divide). Build with
# MARCH=rv32im sw/build.sh sw/mext/muldiv.S. Expected values are the ones the
# RISC-V spec defines, written out by hand (not computed by the ISA model).
# Reports 1 = pass, (line << 1) | 1 = fail.

#define CHECK(reg, value) li t6, value; beq reg, t6, 1f; li a0, (__LINE__ << 1) | 1; j report; 1:

    .text
    .globl _start
_start:
    # ---- multiply: low word and the three high-word variants ----
    li   a1, 0x80000000             # -2^31
    li   a2, -1                     # 0xFFFFFFFF
    li   a3, 7
    li   a4, -2
    mul    t0, a3, a4
    CHECK(t0, -14)
    mul    t0, a2, a2               # (-1) * (-1)
    CHECK(t0, 1)
    mulh   t0, a1, a1               # (-2^31)^2 = 2^62
    CHECK(t0, 0x40000000)
    mulh   t0, a2, a3               # -7: high word is all ones
    CHECK(t0, -1)
    mulhu  t0, a2, a2               # (2^32-1)^2
    CHECK(t0, 0xFFFFFFFE)
    mulhsu t0, a2, a2               # -1 * (2^32-1)
    CHECK(t0, -1)
    mulhsu t0, a1, a2               # -2^31 * (2^32-1)
    CHECK(t0, 0x80000000)
    mulhsu t0, a3, a2               # 7 * (2^32-1)
    CHECK(t0, 6)

    # ---- divide: rounding toward zero, remainder takes the dividend's sign ----
    li   a5, -7
    li   a6, 2
    div  t0, a5, a6
    CHECK(t0, -3)
    rem  t0, a5, a6
    CHECK(t0, -1)
    div  t0, a3, a4                 # 7 / -2
    CHECK(t0, -3)
    rem  t0, a3, a4
    CHECK(t0, 1)
    divu t0, a2, a6                 # 0xFFFFFFFF / 2
    CHECK(t0, 0x7FFFFFFF)
    remu t0, a2, a6
    CHECK(t0, 1)
    divu t0, a5, a3                 # 0xFFFFFFF9 / 7
    CHECK(t0, 0x24924923)
    remu t0, a5, a3                 # 4294967289 - 7 * 613566755
    CHECK(t0, 4)

    # ---- the special cases: no trap, fixed results ----
    div  t0, a3, zero               # x / 0 = -1
    CHECK(t0, -1)
    divu t0, a3, zero               # = 2^32 - 1
    CHECK(t0, -1)
    rem  t0, a5, zero               # x % 0 = x
    CHECK(t0, -7)
    remu t0, a5, zero
    CHECK(t0, -7)
    div  t0, a1, a2                 # -2^31 / -1 overflows to -2^31
    CHECK(t0, 0x80000000)
    rem  t0, a1, a2                 # ... remainder 0
    CHECK(t0, 0)

    # ---- hazards: results used at once, back-to-back, by a branch, x0 ----
    li   t1, 1000
    li   t2, 7
    div  t3, t1, t2                 # 142
    addi t3, t3, 1                  # uses the quotient in the next cycle
    CHECK(t3, 143)
    rem  t3, t1, t2                 # 6
    mul  t3, t3, t3                 # 36: mul right after a divide, dependent
    mul  t3, t3, t2                 # 252
    CHECK(t3, 252)
    div  t4, t1, t2
    div  t4, t4, t2                 # back-to-back dependent divides: 142 / 7 = 20
    CHECK(t4, 20)
    lw   t5, data_word              # load-use into a multiply
    mul  t5, t5, t2
    CHECK(t5, 0x2A)                 # 6 * 7
    mul  zero, t1, t2               # writes nothing
    CHECK(zero, 0)
    div  t3, t1, t2
    li   t6, 142
    bne  t3, t6, fail_branch        # divide result straight into a branch
    lui  s0, 0x3                    # 0x3000: data, far from the code
    sw   t3, 0(s0)                  # and into store data
    lw   t3, 0(s0)
    CHECK(t3, 142)

    li   a0, 1
    j    report
fail_branch:
    li   a0, (__LINE__ << 1) | 1
report:
    lui  t0, 0x10002
    sw   a0, 0(t0)
2:  j    2b

    .align 2
data_word:
    .word 6
