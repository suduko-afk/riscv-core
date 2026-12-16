// CPI benchmark: a mix of typical integer work (sorting, CRC, text, matrix),
// self-checking. main() returns 0 on pass or an error code.
#include <stdint.h>

#define N 64
static volatile uint32_t seed = 0x2545F491u;   // volatile: not precomputed
static uint32_t rng_state;
static uint32_t data[N];
static uint32_t mat[8][8], mat_t[8][8];
static const char text[] = "the quick brown fox jumps over the lazy dog, "
                           "then naps in the sun 0123456789";

static uint32_t rng(void)                        // xorshift32
{
    uint32_t x = rng_state;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return rng_state = x;
}

static void insertion_sort(uint32_t *a, uint32_t n)  // loads, stores, branches
{
    for (uint32_t i = 1; i < n; i++) {
        uint32_t v = a[i], j = i;
        while (j > 0 && a[j - 1] > v) { a[j] = a[j - 1]; j--; }
        a[j] = v;
    }
}

static uint32_t crc32(const char *p, uint32_t n)     // shifts, xor, branches
{
    uint32_t crc = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < n; i++) {
        crc ^= (uint8_t)p[i];
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

static uint32_t count_words(const char *s)           // byte loads, branches
{
    uint32_t words = 0, in_word = 0;
    for (; *s; s++) {
        int letter = (*s >= 'a' && *s <= 'z') || (*s >= '0' && *s <= '9');
        if (letter && !in_word) words++;
        in_word = letter;
    }
    return words;
}

int main(void)
{
    rng_state = seed;
    uint32_t sum = 0;
    for (uint32_t i = 0; i < N; i++) { data[i] = rng() & 0xFFFF; sum += data[i]; }
    insertion_sort(data, N);
    uint32_t sum2 = 0;
    for (uint32_t i = 0; i < N; i++) {
        if (i > 0 && data[i - 1] > data[i]) return 1;     // not sorted
        sum2 += data[i];
    }
    if (sum2 != sum) return 2;                            // lost a value
    if (sum != 2051361u) return 3;
    if (data[0] != 569u || data[N - 1] != 64470u) return 4;

    if (crc32(text, sizeof text - 1) != 0x01ACB5B4u) return 5;
    if (count_words(text) != 15u) return 6;

    uint32_t trace = 0;
    for (uint32_t r = 0; r < 8; r++)
        for (uint32_t c = 0; c < 8; c++) mat[r][c] = rng() & 0xFF;
    for (int rep = 0; rep < 4; rep++) {
        for (uint32_t r = 0; r < 8; r++)
            for (uint32_t c = 0; c < 8; c++) mat_t[c][r] = mat[r][c] + (uint32_t)rep;
        for (uint32_t i = 0; i < 8; i++) trace += mat_t[i][i];
    }
    if (trace != 4468u) return 7;
    return 0;
}
