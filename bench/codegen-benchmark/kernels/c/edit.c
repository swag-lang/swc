#include <stdio.h>
#include <stdint.h>
#define N 14000
static uint8_t a[N], b[N];
static uint32_t row[N + 1];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static uint32_t least(uint32_t x, uint32_t y) { return x < y ? x : y; }
int main(void) {
  for (long i = 0; i < N; i++) a[i] = (uint8_t)(next() >> 5 & 3);
  for (long i = 0, k = 0; i < N; i++) { uint32_t v = next() >> 5 & 31; b[i] = v < 4 ? (uint8_t)v : a[k % N]; k += v == 4 ? 2 : v == 5 ? 0 : 1; }
  for (uint32_t j = 0; j <= N; j++) row[j] = j;
  uint64_t sum = 0;
  for (uint32_t i = 1; i <= N; i++) {
    uint32_t corner = row[0]; row[0] = i;
    for (long j = 1; j <= N; j++) {
      uint32_t up = row[j], change = corner + (a[i - 1] != b[j - 1]);
      row[j] = least(change, least(up, row[j - 1]) + 1); corner = up;
    }
    sum += row[N];
  }
  printf("%u %llu\n", row[N], (unsigned long long)sum); return 0;
}
