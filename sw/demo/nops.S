# Phase 3 demo: this program runs correctly on the pipeline even with the
# hazard unit switched OFF (HAZARD=0), because NOPs do its job by hand:
#   - 2 NOPs between writing a register and reading it
#   - 2 NOPs after every branch/jump (without a flush, the 2 instructions
#     behind a taken branch run anyway)
    .text
    .globl _start
_start:
    li   x5, 0                      # sum
    li   x6, 10                     # i
    nop
    nop
loop:
    add  x5, x5, x6
    addi x6, x6, -1
    nop
    nop
    bne  x6, x0, loop
    nop
    nop
    li   x7, 55
    lui  x8, 0x2
    nop
    nop
    sw   x5, 0(x8)
    lw   x9, 0(x8)
    nop
    nop
    bne  x9, x7, fail
    nop
    nop
    li   a0, 1                      # pass
    j    done
    nop
    nop
fail:
    li   a0, 3                      # fail, code 1
done:
    lui  t0, 0x10000
    nop
    nop
    sw   a0, 0(t0)
1:  j    1b
