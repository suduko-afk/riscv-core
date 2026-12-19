# Directed test for store/load ordering through the write buffer (it is plain
# RV32I, so it runs on every SoC). Stores go to lines that are NOT in the
# D-cache (no-write-allocate), so a following load misses and must read memory
# only after every buffered store has been written. Reports 1 = pass,
# (line << 1) | 1 = fail.

#define CHECK(reg, value) li t6, value; beq reg, t6, 1f; li a0, (__LINE__ << 1) | 1; j report; 1:

    .text
    .globl _start
_start:
    lui  s0, 0x3                    # 0x3000: never touched before, so not cached

    # two queued stores, then load the SECOND one at once
    li   t1, 0x11
    li   t2, 0x22
    sw   t1, 0(s0)
    sw   t2, 16(s0)                 # another line
    lw   t3, 16(s0)                 # must wait for both writes
    CHECK(t3, 0x22)
    lw   t3, 0(s0)
    CHECK(t3, 0x11)

    # more stores than buffer entries, all to new lines, then read all back
    li   t1, 0xA1
    sw   t1, 64(s0)
    li   t1, 0xA2
    sw   t1, 80(s0)
    li   t1, 0xA3
    sw   t1, 96(s0)
    li   t1, 0xA4
    sw   t1, 112(s0)
    lw   t3, 112(s0)
    CHECK(t3, 0xA4)
    lw   t3, 64(s0)
    CHECK(t3, 0xA1)
    lw   t3, 96(s0)
    CHECK(t3, 0xA3)

    # byte and halfword stores to the same word, then a word load
    sw   zero, 128(s0)
    li   t1, 0x55
    sb   t1, 129(s0)
    li   t1, 0x7788
    sh   t1, 130(s0)
    lw   t3, 128(s0)
    CHECK(t3, 0x77885500)

    # a store that hits a cached line must update the cache and memory:
    # read 0x3000 so it is cached, overwrite it, read it back, then evict it
    # from a small cache by reading other lines and read it again
    lw   t3, 0(s0)                  # 0x3000 now in the cache
    li   t1, 0x99
    sw   t1, 0(s0)                  # hit: cache + buffered write
    lw   t3, 0(s0)
    CHECK(t3, 0x99)
    lui  s1, 0x2                    # 0x2000 maps to the same set in 256 B..4 KB caches
    lw   t3, 0(s1)
    lui  s1, 0x1
    lw   t3, 0(s1)
    lw   t3, 0(s0)                  # from memory (or cache): must be 0x99
    CHECK(t3, 0x99)

    li   a0, 1
    j    report
report:
    lui  t0, 0x10002
    sw   a0, 0(t0)
2:  j    2b
