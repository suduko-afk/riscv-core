// M-extension benchmark (stretch goal B): integer work that multiplies and
// divides, self-checking. main() returns 0 on pass or an error code.
// run_tests.sh builds it twice from the same source:
//   mbench   -march=rv32i  : the compiler calls libgcc's software routines
//                            (__mulsi3, __udivsi3, ...) for every * / %
//   mbench_m -march=rv32im : mul, mulhu, div, rem, ... in hardware
// -DKERNELS=<mask> runs only some kernels (tools/mext_table.py uses it to
// measure each one on its own); the default runs all four.
#include <stdint.h>

#ifndef KERNELS
#define KERNELS 0xF
#endif

#define N 8
static volatile uint32_t seed = 0x1234567u;    // volatile: not precomputed
static uint32_t lcg_state;
static int32_t a[N][N], b[N][N], c[N][N];
static char buf[16];

static uint32_t lcg(void)                         // MUL: x * 1664525 + 1013904223
{
    return lcg_state = lcg_state * 1664525u + 1013904223u;
}

// Kernel 1: 8x8 signed matrix multiply (512 MULs).
static uint32_t k_matmul(void)
{
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            a[i][j] = (int32_t)(lcg() >> 16) - 32768;
            b[i][j] = (int32_t)(lcg() >> 20) - 2048;
        }
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int32_t s = 0;
            for (int k = 0; k < N; k++) s += a[i][k] * b[k][j];
            c[i][j] = s;
        }
    uint32_t sum = 0;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) sum = sum * 31u + (uint32_t)c[i][j];
    return sum;
}

// Kernel 2: random numbers in a range without division, (x * n) >> 32
// (MULHU via a 64-bit product), as used for hashing and sampling.
static uint32_t k_range(void)
{
    uint32_t hist[10];
    for (int i = 0; i < 10; i++) hist[i] = 0;    // a loop, not = {0}: no memset here
    for (int i = 0; i < 200; i++) {
        uint32_t r = (uint32_t)(((uint64_t)lcg() * 10u) >> 32);
        hist[r]++;
    }
    uint32_t sum = 0;
    for (int i = 0; i < 10; i++) sum = sum * 7u + hist[i];
    return sum;
}

// Kernel 3: printing numbers in decimal (divide and modulo by 10). The
// divisor is a constant, so a compiler can use MULHU + shift instead of the
// divider; GCC 13 keeps DIVU/REMU, newer versions may not (see docs/mext.md).
static uint32_t k_utoa(void)
{
    uint32_t sum = 0;
    for (int n = 0; n < 40; n++) {
        uint32_t v = lcg(), len = 0;
        char *p = buf + sizeof buf;
        do { *--p = (char)('0' + v % 10u); v /= 10u; len++; } while (v);
        for (uint32_t i = 0; i < len; i++) sum = sum * 3u + (uint8_t)p[i];
    }
    return sum;
}

// Kernel 4: greatest common divisor (REMU by a variable) and signed
// averages (DIV, REM: rounding toward zero).
static uint32_t k_gcd(void)
{
    uint32_t sum = 0;
    for (int n = 0; n < 30; n++) {
        uint32_t x = lcg() >> 8, y = lcg() >> 12;
        while (y) { uint32_t t = x % y; x = y; y = t; }
        int32_t s = (int32_t)lcg() >> 1, d = (int32_t)(lcg() >> 24) - 128;
        if (d == 0) d = 3;
        sum = sum * 5u + x + (uint32_t)(s / d) + (uint32_t)(s % d);
    }
    return sum;
}

int main(void)
{
    lcg_state = seed;
    if ((KERNELS & 1) && k_matmul() != 0x79CEF933u) return 1;
    lcg_state = seed;
    if ((KERNELS & 2) && k_range()  != 0x37DBCCFAu) return 2;
    lcg_state = seed;
    if ((KERNELS & 4) && k_utoa()   != 0x4FCFD83Au) return 3;
    lcg_state = seed;
    if ((KERNELS & 8) && k_gcd()    != 0xADBFF864u) return 4;
    return 0;
}
