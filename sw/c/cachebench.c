// Phase 4 cache benchmark: code and data working sets of different sizes,
// so the hit rates depend on the cache size. Self-checking.
//   data: sums over 256 B, 768 B and 2 KB of an array, several passes each
//   code: a ~1.3 KB straight-line function called in a loop
#include <stdint.h>

#define WORDS 512                                // 2 KB array
static uint32_t big[WORDS];
static volatile uint32_t seed = 0x1234567u;      // volatile: not precomputed

static uint32_t sum_range(uint32_t n_words, uint32_t passes)
{
    uint32_t s = 0;
    for (uint32_t p = 0; p < passes; p++)
        for (uint32_t i = 0; i < n_words; i++)
            s += big[i] ^ p;
    return s;
}

// ~1.3 KB of code: 64 steps of 5 instructions, no loops
#define STEP(k)   x = (x ^ (x << 5)) + (k); x ^= x >> 7;
#define STEP8(k)  STEP(k) STEP(k+1) STEP(k+2) STEP(k+3) STEP(k+4) STEP(k+5) STEP(k+6) STEP(k+7)
__attribute__((noinline)) static uint32_t big_code(uint32_t x)
{
    STEP8(1) STEP8(11) STEP8(21) STEP8(31) STEP8(41) STEP8(51) STEP8(61) STEP8(71)
    return x;
}

int main(void)
{
    uint32_t x = seed;
    for (uint32_t i = 0; i < WORDS; i++) {        // fill with xorshift32 values
        x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        big[i] = x;
    }
    if (sum_range(64, 16)  != 2915691264u)  return 1;   // fits in 256 B
    if (sum_range(192, 8)  != 969206144u)  return 2;   // fits in 1 KB
    if (sum_range(512, 4)  != 3304061616u)   return 3;   // fits in 4 KB

    uint32_t h = 0;
    for (uint32_t r = 0; r < 16; r++) h = big_code(h + r);
    if (h != 2126747920u) return 4;
    return 0;
}
