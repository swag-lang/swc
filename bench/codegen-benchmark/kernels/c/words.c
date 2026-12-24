#include <stdio.h>
#include <stdint.h>
#define N 8000000
#define MOST 2000000
typedef struct { uint32_t at, size; } Word;
static uint8_t text[N];
static Word words[MOST];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static int is_letter(uint8_t c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
static uint8_t lower(uint8_t c) { return c >= 'A' && c <= 'Z' ? (uint8_t)(c + 32) : c; }
static int compare(Word a, Word b) {
  uint32_t n = a.size < b.size ? a.size : b.size;
  for (uint32_t i = 0; i < n; i++) { int d = (int)lower(text[a.at + i]) - (int)lower(text[b.at + i]); if (d) return d; }
  return (int)a.size - (int)b.size;
}
static void sort(long lo, long hi) {
  while (lo < hi) {
    Word p = words[(lo + hi) >> 1]; long i = lo, j = hi;
    while (i <= j) { while (compare(words[i], p) < 0) i++; while (compare(words[j], p) > 0) j--; if (i <= j) { Word t = words[i]; words[i] = words[j]; words[j] = t; i++; j--; } }
    if (j - lo < hi - i) { sort(lo, j); lo = i; } else { sort(i, hi); hi = j; }
  }
}
int main(void) {
  for (long i = 0; i < N; i++) { uint32_t v = next() % 128; text[i] = v < 100 ? (uint8_t)('a' + v % 5 * (v % 3 + 1)) : v < 110 ? (uint8_t)('A' + v % 12) : v < 125 ? ' ' : '.'; }
  long count = 0, i = 0;
  while (i < N) { while (i < N && !is_letter(text[i])) i++; long at = i; while (i < N && is_letter(text[i])) i++; if (i > at) { words[count].at = (uint32_t)at; words[count].size = (uint32_t)(i - at); count++; } }
  sort(0, count - 1);
  long kinds = 0, most = 0, run = 0; uint64_t sum = 0;
  for (long k = 0; k < count; k++) { run = k && compare(words[k - 1], words[k]) == 0 ? run + 1 : 1; kinds += run == 1; most = run > most ? run : most; sum += (uint64_t)words[k].size * (uint64_t)(k & 1023); }
  printf("%ld %ld %ld %llu\n", count, kinds, most, (unsigned long long)sum); return 0;
}
