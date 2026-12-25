#include <stdio.h>
#include <stdint.h>
#define N 24000000
static const char Letters[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static uint8_t data[N], back[N], text[N / 3 * 4];
static uint8_t values[256];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static long encode(const uint8_t *from, long size, uint8_t *to) {
  long at = 0;
  for (long i = 0; i + 2 < size; i += 3) {
    uint32_t v = (uint32_t)from[i] << 16 | (uint32_t)from[i + 1] << 8 | from[i + 2];
    to[at++] = Letters[v >> 18]; to[at++] = Letters[v >> 12 & 63]; to[at++] = Letters[v >> 6 & 63]; to[at++] = Letters[v & 63];
  }
  return at;
}
static long decode(const uint8_t *from, long size, uint8_t *to) {
  long at = 0;
  for (long i = 0; i + 3 < size; i += 4) {
    uint8_t a = values[from[i]], b = values[from[i + 1]], c = values[from[i + 2]], d = values[from[i + 3]];
    if ((a | b | c | d) & 0x80) return -1;
    uint32_t v = (uint32_t)a << 18 | (uint32_t)b << 12 | (uint32_t)c << 6 | d;
    to[at++] = v >> 16; to[at++] = v >> 8; to[at++] = v;
  }
  return at;
}
int main(void) {
  for (int i = 0; i < 256; i++) values[i] = 255;
  for (int i = 0; i < 64; i++) values[(uint8_t)Letters[i]] = i;
  for (long i = 0; i < N; i++) data[i] = next();
  long size = 0, done = 0; uint64_t sum = 0;
  for (int round = 0; round < 8; round++) {
    size = encode(data, N, text); done = decode(text, size, back);
    for (long i = 0; i < done; i++) sum += back[i] == data[i];
    sum = sum * 3 + text[round * 1000]; data[round] ^= 1;
  }
  printf("%ld %ld %llu\n", size, done, (unsigned long long)sum); return 0;
}
