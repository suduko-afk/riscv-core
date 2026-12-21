# Directed test for CSRs and exceptions (stretch goal C). Build with
# MARCH=rv32im_zicsr sw/build.sh sw/csr/traps.S. Expected values come from
# the RISC-V privileged spec, written out by hand (not from the ISA model).
# What the official rv32mi tests do not cover: the exact mepc/mcause/mtval of
# every exception, mstatus.MIE/MPIE through a trap and MRET, an exception right
# after a CSR write, minstret not counting trapping instructions, and the
# read/write rules of CSRRS/CSRRC with x0.
# Reports 1 = pass, (line << 1) | 1 = fail.

#define CHECK(reg, value) li t6, value; beq reg, t6, 1f; li a0, (__LINE__ << 1) | 1; j report; 1:
# The handler stores mepc, mcause, mtval in s2, s3, s4 and returns to mepc + 4.
#define TRAPPED(pc_label, cause, tval) \
    la t6, pc_label; bne s2, t6, fail_trap; CHECK(s3, cause); CHECK(s4, tval)
# the same, when mtval is an address (a label)
#define TRAPPED_AT(pc_label, cause, tval_label) \
    la t6, pc_label; bne s2, t6, fail_trap; CHECK(s3, cause); \
    la t6, tval_label; bne s4, t6, fail_trap

    .text
    .globl _start
_start:
    la   t0, handler
    csrw mtvec, t0

    # ---- reset values and read-only CSRs ----
    csrr a1, misa
    CHECK(a1, 0x40001100)                   # RV32, I, M
    csrr a1, mhartid
    CHECK(a1, 0)
    csrr a1, mstatus
    CHECK(a1, 0x1800)                       # MPP = M (only M mode), MIE = MPIE = 0

    # ---- CSRRW/S/C and the immediate forms on mscratch ----
    li   a2, 0x12345678
    csrrw a1, mscratch, a2                  # returns the old value (reset 0)
    CHECK(a1, 0)
    li   a2, 0x0000F00F
    csrrs a1, mscratch, a2
    CHECK(a1, 0x12345678)
    li   a2, 0x00000678
    csrrc a1, mscratch, a2
    CHECK(a1, 0x1234F67F)
    csrrsi a1, mscratch, 0x1F
    CHECK(a1, 0x1234F007)
    csrrci a1, mscratch, 0x03
    CHECK(a1, 0x1234F01F)
    csrrwi a1, mscratch, 0x15
    CHECK(a1, 0x1234F01C)
    csrr a1, mscratch
    CHECK(a1, 0x15)
    csrw mscratch, a2                       # rd = x0: write only
    csrr a1, mscratch
    CHECK(a1, 0x678)

    # ---- reading a read-only CSR is fine, writing it is illegal ----
    csrrs a1, mhartid, x0                   # rs1 = x0: no write, no trap
    CHECK(a1, 0)
t_ro:
    csrw mhartid, a2                        # write to read-only: illegal
    TRAPPED(t_ro, 2, 0xF1461073)
t_nocsr:
    csrr a1, 0x7C0                          # a CSR that does not exist: illegal
    TRAPPED(t_nocsr, 2, 0x7C0025F3)

    # ---- every exception: mepc, mcause, mtval ----
t_ecall:
    ecall
    TRAPPED(t_ecall, 11, 0)
t_ebreak:
    ebreak
    TRAPPED_AT(t_ebreak, 3, t_ebreak)
t_illegal:
    .word 0xFFFFFFFF                        # not an instruction
    TRAPPED(t_illegal, 2, 0xFFFFFFFF)
    li   a3, 0x1001
t_lw:
    lw   a1, 2(a3)                          # misaligned load: mtval = address
    TRAPPED(t_lw, 4, 0x1003)
t_lh:
    lh   a1, 0(a3)
    TRAPPED(t_lh, 4, 0x1001)
t_sw:
    sw   a1, 1(a3)                          # misaligned store
    TRAPPED(t_sw, 6, 0x1002)
t_sh:
    sh   a1, 2(a3)
    TRAPPED(t_sh, 6, 0x1003)
    la   a3, after_jr
t_jalr:
    jalr ra, 2(a3)                          # target not 4-aligned: misaligned fetch
    TRAPPED_AT(t_jalr, 0, after_jr + 2)     # at the jump, mtval = the target
after_jr:
    li   a4, 1
t_beq:
    beq  a4, a4, .+6                        # taken branch to a misaligned target
    TRAPPED_AT(t_beq, 0, t_beq + 6)

    # ---- a trapping instruction has no side effects ----
    li   a1, 0x55
    li   a3, 0x1001
t_noside:
    lw   a1, 2(a3)                          # rd must keep its old value
    CHECK(a1, 0x55)
    la   a3, word
t_nostore:
    sw   a3, 1(a3)                          # memory must not change
    lw   a1, 0(a3)
    CHECK(a1, 0x600DF00D)
    # an exception right after a CSR write: the write happened, the trap is precise
t_csr_then:
    csrwi mscratch, 9
    ecall
    csrr a1, mscratch
    CHECK(a1, 9)
    la   t6, t_csr_then + 4
    bne  s2, t6, fail_trap

    # ---- minstret counts retired instructions; traps do not retire ----
    csrr a1, minstret
    nop
    nop
    csrr a2, minstret
    sub  a2, a2, a1
    CHECK(a2, 3)                            # nop, nop, and the first csrr
    csrr a1, minstret
    ecall                                   # does not retire...
    csrr a2, minstret                       # ...but the handler's instructions do
    sub  a2, a2, a1
    CHECK(a2, 1 + 7)                        # the first csrr + the 7 handler instructions

    # ---- MRET: MIE <- MPIE, MPIE <- 1; a trap: MPIE <- MIE, MIE <- 0 ----
    li   a1, 0x80                           # MPIE = 1, MIE = 0
    csrw mstatus, a1
    la   a1, after_mret
    csrw mepc, a1
    mret
    j    fail
after_mret:
    csrr a1, mstatus
    CHECK(a1, 0x1888)                       # MIE = 1 (from MPIE), MPIE = 1, MPP = 3
    ecall                                   # handler sees MIE = 0, MPIE = 1
    CHECK(s5, 0x1880)
    csrr a1, mstatus                        # after its MRET: MIE = 1 again
    CHECK(a1, 0x1888)
    csrw mstatus, zero
    csrr a1, mstatus
    CHECK(a1, 0x1800)

    # ---- WARL fields: mepc[1:0] = 0, mtvec MODE 2/3 reserved ----
    li   a1, 0x203
    csrw mepc, a1
    csrr a1, mepc
    CHECK(a1, 0x200)
    csrr s6, mtvec
    li   a1, 0x302
    csrw mtvec, a1
    csrr a1, mtvec
    CHECK(a1, 0x300)
    csrw mtvec, s6

    li   a0, 1
    j    report
fail_trap:
    li   a0, (9999 << 1) | 1                # a trap at the wrong pc
    j    report
fail:
    li   a0, (9998 << 1) | 1
report:
    lui  t0, 0x10002
    sw   a0, 0(t0)
2:  j    2b

    .align 2
handler:                                    # 7 instructions, all retire
    csrr s2, mepc
    csrr s3, mcause
    csrr s4, mtval
    csrr s5, mstatus
    addi t5, s2, 4                          # return past the trapping instruction
    csrw mepc, t5
    mret

    .align 2
word:
    .word 0x600DF00D
