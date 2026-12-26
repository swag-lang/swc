#include <stdio.h>
#include <stdint.h>
#define N 2000000
static uint64_t values[N]; static uint8_t packed[N * 10];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static uint8_t *put(uint8_t *p, uint64_t x) {
  while (x >= 128) { *p++ = (uint8_t)(x | 128); x >>= 7; }
  *p++ = (uint8_t)x; return p;
}
static const uint8_t *get(const uint8_t *p, uint64_t *x) {
  uint64_t value = 0; int shift = 0;
  while (*p & 128) { value |= (uint64_t)(*p++ & 127) << shift; shift += 7; }
  *x = value | (uint64_t)*p++ << shift; return p;
}
int main(void) {
  for (long i = 0; i < N; i++) { uint64_t x = (uint64_t)next() << 24 | next(); values[i] = x >> (next() % 48); }
  uint64_t sum = 0; long size = 0;
  for (int round = 0; round < 10; round++) {
    uint8_t *end = packed; int64_t last = 0;
    /* A difference with the value before, whose sign goes in its lowest bit. */
    for (long i = 0; i < N; i++) {
      int64_t d = (int64_t)values[i] - last; last = (int64_t)values[i];
      end = put(end, (uint64_t)d << 1 ^ (uint64_t)(d >> 63));
    }
    size += end - packed; last = 0;
    for (const uint8_t *p = packed; p < end;) {
      uint64_t x; p = get(p, &x);
      last += (int64_t)(x >> 1 ^ -(x & 1)); sum = sum * 31 + (uint64_t)last;
    }
    values[round * 1000] ^= 0xFFFF;
  }
  printf("%ld %llu\n", size, (unsigned long long)sum); return 0;
}
