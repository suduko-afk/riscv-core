// Phase 2 checkpoint: Fibonacci three ways, self-checking.
// main() returns 0 on pass or an error code; crt0 reports it to TOHOST.
#include <stdint.h>

static volatile uint32_t n_max = 40;     // volatile: compiler can't precompute
static uint32_t table[41];               // in .bss, so crt0 must zero it
static uint8_t  low_bytes[41];           // exercises sb / lbu
static int16_t  diffs[41];               // exercises sh / lh (signed)

static uint32_t fib_iter(uint32_t n)
{
    uint32_t a = 0, b = 1;
    while (n--) { uint32_t t = a + b; a = b; b = t; }
    return a;
}

static uint32_t fib_rec(uint32_t n)      // deep calls: jal/jalr + stack
{
    return n < 2 ? n : fib_rec(n - 1) + fib_rec(n - 2);
}

int main(void)
{
    uint32_t n = n_max;

    table[0] = 0; table[1] = 1;
    for (uint32_t i = 2; i <= n; i++) table[i] = table[i - 1] + table[i - 2];

    if (table[10] != 55)        return 1;
    if (table[30] != 832040)    return 2;
    if (table[40] != 102334155) return 3;

    for (uint32_t i = 0; i <= n; i++)
        if (fib_iter(i) != table[i]) return 4;

    for (uint32_t i = 0; i <= 10; i++)
        if (fib_rec(i) != table[i]) return 5;

    for (uint32_t i = 0; i <= n; i++) {
        low_bytes[i] = (uint8_t)table[i];
        diffs[i] = (int16_t)(table[i & 15] - table[(i + 5) & 15]);  // often negative
    }
    uint32_t sum = 0;
    int32_t  sdiff = 0;
    for (uint32_t i = 0; i <= n; i++) { sum += low_bytes[i]; sdiff += diffs[i]; }
    if (sum != 3895)   return 6;
    if (sdiff != -548)  return 7;

    return 0;
}
