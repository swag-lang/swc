#include <stdio.h>
#include <stdint.h>
#define N 300000
static int32_t sizes[N], ends[N + 1], cost[N + 1], breaks[N + 1];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
int main(void) {
  for (long i = 0; i < N; i++) { sizes[i] = 1 + (int)(next() % 6 + next() % 5); if (i % 97 == 96) sizes[i] = -sizes[i]; }
  uint64_t sum = 0; long lines = 0;
  for (int width = 60; width < 140; width += 4) {
    /* The words of a paragraph go in the lines whose empty ends have the least sum of squares, but for the last line. */
    long first = 0;
    while (first < N) {
      long last = first;
      while (last < N && sizes[last] > 0) last++;
      if (last < N) last++;
      long count = last - first;
      cost[0] = 0; ends[0] = 0;
      for (long i = 1; i <= count; i++) {
        int32_t size = sizes[first + i - 1];
        ends[i] = ends[i - 1] + (size < 0 ? -size : size) + 1;
        int32_t best = INT32_MAX, from = 0;
        for (long j = i - 1; j >= 0; j--) {
          int32_t empty = width - (ends[i] - ends[j] - 1);
          if (empty < 0) break;
          int32_t total = cost[j] + (i == count ? 0 : empty * empty);
          if (total < best) { best = total; from = (int32_t)j; }
        }
        cost[i] = best; breaks[i] = from;
      }
      for (long i = count; i > 0; i = breaks[i]) lines++;
      sum = sum * 31 + (uint64_t)cost[count];
      first = last;
    }
  }
  printf("%ld %llu\n", lines, (unsigned long long)sum); return 0;
}
