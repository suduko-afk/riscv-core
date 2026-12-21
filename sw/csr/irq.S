# Interrupt test (stretch goal C): software and timer interrupts from the
# CLINT, vectored mtvec, priorities, masking by mstatus.MIE and by mie, WFI.
# Build with MARCH=rv32im_zicsr sw/build.sh sw/csr/irq.S.
# Reports 1 = pass, (line << 1) | 1 = fail.

#define CHECK(reg, value) li t6, value; beq reg, t6, 1f; li a0, (__LINE__ << 1) | 1; j report; 1:
#define FAIL li a0, (__LINE__ << 1) | 1; j report

    .equ MSIP,      0x02000000
    .equ MTIMECMP,  0x02004000
    .equ MTIME,     0x0200BFF8
    .equ PERIOD,    300                     # timer period in cycles

    .text
    .globl _start
_start:
    la   t0, vectors
    ori  t0, t0, 1                          # MODE = 1: vectored
    csrw mtvec, t0
    li   s0, MSIP
    li   s1, MTIMECMP
    li   s2, MTIME
    li   s3, 0                              # software interrupts taken
    li   s4, 0                              # timer interrupts taken
    li   s5, 0                              # order of interrupts: 4 bits each

    # ---- masked: pending but MIE = 0 or the mie bit off -> not taken ----
    li   t0, 1
    sw   t0, 0(s0)                          # msip = 1
    csrr a1, mip
    andi a1, a1, 0x8
    CHECK(a1, 0x8)                          # MSIP pending
    li   t0, 0x8
    csrw mie, t0                            # MSIE on, but mstatus.MIE = 0
    li   t1, 40
1:  addi t1, t1, -1
    bnez t1, 1b
    CHECK(s3, 0)                            # not taken
    csrw mie, zero
    csrsi mstatus, 0x8                      # MIE on, but MSIE off
    li   t1, 40
1:  addi t1, t1, -1
    bnez t1, 1b
    CHECK(s3, 0)

    # ---- software interrupt: taken once enabled, through vector 3 ----
    li   t0, 0x8
    csrw mie, t0                            # now it fires
    li   t1, 1000
1:  bnez s3, 2f
    addi t1, t1, -1
    bnez t1, 1b
    FAIL                                    # never taken
2:  CHECK(s3, 1)
    csrr a1, mstatus
    andi a1, a1, 0x88
    CHECK(a1, 0x88)                         # MRET restored MIE = 1, MPIE = 1

    # ---- timer interrupt: three periods, waiting in WFI ----
    li   s5, 0
    lw   t0, 0(s2)                          # mtime low
    lw   t1, 4(s2)                          # mtime high
    addi t2, t0, PERIOD
    sltu t3, t2, t0                         # carry into the high word
    add  t1, t1, t3
    li   t4, -1
    sw   t4, 0(s1)                          # no spurious match while the halves change
    sw   t1, 4(s1)
    sw   t2, 0(s1)
    li   t0, 0x80
    csrw mie, t0                            # MTIE
    li   t1, 2000                           # WFI may be a no-op: keep looping
1:  wfi
    li   t0, 3
    beq  s4, t0, 2f
    addi t1, t1, -1
    bnez t1, 1b
    FAIL
2:  csrw mie, zero

    # ---- priority: software (3) before timer (7) when both are pending ----
    csrci mstatus, 0x8
    li   s5, 0
    li   t0, 1
    sw   t0, 0(s0)                          # msip = 1
    sw   zero, 4(s1)                        # mtimecmp = 0: timer pending
    sw   zero, 0(s1)
    li   t0, 0x88
    csrw mie, t0
    csrsi mstatus, 0x8                      # both pending at once
    li   t1, 1000
1:  li   t0, 0x37                           # software first, then timer, in s5
    beq  s5, t0, 2f
    addi t1, t1, -1
    bnez t1, 1b
    FAIL
2:  csrw mie, zero
    csrci mstatus, 0x8

    li   a0, 1
report:
    lui  t0, 0x10002
    sw   a0, 0(t0)
3:  j    3b

    # ---- handlers: entry n is at mtvec base + 4 * n ----
    .align 6
vectors:
    j    exception                          # 0: exceptions
    .rept 2
    j    unexpected
    .endr
    j    soft_irq                           # 3: machine software interrupt
    .rept 3
    j    unexpected
    .endr
    j    timer_irq                          # 7: machine timer interrupt
    .rept 3
    j    unexpected
    .endr
    j    unexpected                         # 11: external (not used here)

soft_irq:
    csrr t5, mcause
    li   t6, 0x80000003
    bne  t5, t6, unexpected
    sw   zero, 0(s0)                        # msip = 0: clear the source
    addi s3, s3, 1
    slli s5, s5, 4
    ori  s5, s5, 3
    mret

timer_irq:
    csrr t5, mcause
    li   t6, 0x80000007
    bne  t5, t6, unexpected
    addi s4, s4, 1
    slli s5, s5, 4
    ori  s5, s5, 7
    lw   t5, 0(s1)                          # mtimecmp += PERIOD (64-bit)
    lw   t6, 4(s1)
    addi a5, t5, PERIOD
    sltu a6, a5, t5
    add  t6, t6, a6
    li   a6, -1
    sw   a6, 0(s1)
    sw   t6, 4(s1)
    sw   a5, 0(s1)
    li   t5, 0x37
    bne  s5, t5, 1f                         # end of the priority test: stop the timer
    li   a6, -1
    sw   a6, 4(s1)
1:  mret

exception:
unexpected:
    li   a0, (9999 << 1) | 1
    j    report
