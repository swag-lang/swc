#include <stdio.h>
#include <stdint.h>
#include <string.h>
#define N 16000000
static uint8_t text[N], packed[N + N / 8], back[N];
static uint32_t table[65536];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }

/* Words of a small language, the first ones being the most frequent. */
static void write_text(void) {
  static uint8_t words[4096][8]; static uint32_t sizes[4096];
  for (int i = 0; i < 4096; i++) { sizes[i] = 2 + next() % 7; for (int k = 0; k < 8; k++) words[i][k] = (uint8_t)('a' + next() % 26); }
  long at = 0;
  while (at < N) {
    uint32_t w = (next() % 4096) * (next() % 4096) >> 12;
    for (uint32_t k = 0; k < sizes[w] && at < N; k++) text[at++] = words[w][k];
    if (at < N) text[at++] = ' ';
  }
}
static uint32_t read32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static long put_length(long o, long n) { while (n >= 255) { packed[o++] = 255; n -= 255; } packed[o++] = (uint8_t)n; return o; }
static long put_run(long o, long from, long count) {
  if (count >= 15) o = put_length(o, count - 15);
  for (long k = 0; k < count; k++) packed[o + k] = text[from + k];
  return o + count;
}
static long compress(void) {
  long i = 0, start = 0, o = 0;
  while (i + 12 < N) {
    uint32_t v = read32(text + i), h = v * 2654435761u >> 16;
    long from = (long)table[h] - 1;
    table[h] = (uint32_t)(i + 1);
    if (from < 0 || i - from > 65535 || read32(text + from) != v) { i++; continue; }
    long size = 4, run = i - start;
    while (i + size < N - 5 && text[from + size] == text[i + size]) size++;
    packed[o++] = (uint8_t)((run < 15 ? run : 15) << 4 | (size - 4 < 15 ? size - 4 : 15));
    o = put_run(o, start, run);
    packed[o++] = (uint8_t)(i - from); packed[o++] = (uint8_t)((i - from) >> 8);
    if (size - 4 >= 15) o = put_length(o, size - 4 - 15);
    i += size; start = i;
  }
  packed[o++] = (uint8_t)((N - start < 15 ? N - start : 15) << 4);
  return put_run(o, start, N - start);
}
static long expand(long count) {
  long i = 0, o = 0;
  while (i < count) {
    uint32_t token = packed[i++]; long run = token >> 4, size = (token & 15) + 4;
    if (run == 15) { uint8_t b; do { b = packed[i++]; run += b; } while (b == 255); }
    for (long k = 0; k < run; k++) back[o + k] = packed[i + k];
    i += run; o += run;
    if (i >= count) break;
    long far = packed[i] | packed[i + 1] << 8; i += 2;
    if (size == 19) { uint8_t b; do { b = packed[i++]; size += b; } while (b == 255); }
    for (long k = 0; k < size; k++) back[o + k] = back[o + k - far];
    o += size;
  }
  return o;
}
int main(void) {
  write_text(); long count = 0, size = 0;
  for (int r = 0; r < 3; r++) { memset(table, 0, sizeof table); count = compress(); size = expand(count); }
  uint32_t h = 2166136261u; for (long i = 0; i < count; i++) h = (h ^ packed[i]) * 16777619u;
  int ok = size == N; for (long i = 0; i < N; i++) if (text[i] != back[i]) ok = 0;
  printf("%ld %u %d\n", count, h, ok); return 0;
}
