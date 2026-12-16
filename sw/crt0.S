# Startup code for C programs: no OS, so we set up everything main() expects.
    .section .text.init
    .globl _start
_start:
    .option push
    .option norelax
    la   gp, __global_pointer$      # for small-data (gp-relative) accesses
    .option pop
    la   sp, __stack_top            # stack grows down from the top of RAM

    la   t0, __bss_start            # zero .bss (C needs globals to start at 0)
    la   t1, __bss_end
1:  bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b

2:  call main
    # Report to the testbench: TOHOST = (main's return value << 1) | 1,
    # so return 0 -> 1 = PASS, return N -> (N<<1)|1 = FAIL with code N.
    slli a0, a0, 1
    ori  a0, a0, 1
    li   t0, 0x10000000
    sw   a0, 0(t0)
3:  j    3b
