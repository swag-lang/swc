#include <stdio.h>
#include <stdint.h>
#define N 1000000
static uint64_t values[N]; static char text[N * 21];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static const char pairs[201] =
  "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869"
  "707172737475767778798081828384858687888990919293949596979899";
static char *put(char *p, uint64_t x) {
  int n = 1;
  for (uint64_t y = x; y >= 10; y /= 10) n++;
  char *end = p + n, *q = end;
  while (x >= 100) { unsigned two = (unsigned)(x % 100) * 2; x /= 100; *--q = pairs[two + 1]; *--q = pairs[two]; }
  if (x >= 10) { *--q = pairs[x * 2 + 1]; *--q = pairs[x * 2]; } else *--q = (char)('0' + x);
  return end;
}
int main(void) {
  for (long i = 0; i < N; i++) { uint64_t x = (uint64_t)next() << 40 | (uint64_t)next() << 20 | next(); values[i] = x >> (next() % 64); }
  uint64_t sum = 0; long size = 0;
  for (int round = 0; round < 6; round++) {
    char *end = text;
    for (long i = 0; i < N; i++) { end = put(end, values[i]); *end++ = '\n'; }
    size += end - text;
    for (const char *p = text; p < end; p++) {
      uint64_t x = 0;
      while (*p >= '0' && *p <= '9') x = x * 10 + (uint64_t)(*p++ - '0');
      sum = sum * 31 + x;
    }
    values[round * 1000] ^= 0xFFFF;
  }
  printf("%ld %llu\n", size, (unsigned long long)sum); return 0;
}
