#include <stdio.h>
#include <stdint.h>
#define N 8000000
static uint8_t deck[52];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static uint32_t highest(uint32_t ranks) { return ranks ? 31 - (uint32_t)__builtin_clz(ranks) : 0; }
/* The highest rank of five that follow each other, an ace counting below the two as well, or zero. */
static uint32_t straight(uint32_t ranks) {
  uint32_t all = ranks << 1 | ranks >> 12;
  return highest((all & all >> 1 & all >> 2 & all >> 3 & all >> 4) << 4);
}
static uint32_t top(uint32_t ranks, int count) {
  uint32_t kept = 0;
  while (count-- > 0 && ranks) { uint32_t one = 1u << highest(ranks); kept |= one; ranks ^= one; }
  return kept;
}
/* The best hand of five among seven cards: its kind, then the ranks that decide. */
static uint32_t valueOf(const uint8_t *cards) {
  uint32_t suits[4] = { 0 }, once = 0, twice = 0, thrice = 0, four = 0;
  for (int i = 0; i < 7; i++) {
    uint32_t bit = 1u << cards[i] / 4;
    suits[cards[i] % 4] |= bit;
    four |= thrice & bit; thrice |= twice & bit; twice |= once & bit; once |= bit;
  }
  for (int s = 0; s < 4; s++)
    if (__builtin_popcount(suits[s]) >= 5) { uint32_t run = straight(suits[s]); return run ? 8u << 26 | run : 5u << 26 | top(suits[s], 5); }
  if (four) return 7u << 26 | highest(four) << 13 | top(once & ~four, 1);
  uint32_t three = 1u << highest(thrice);
  if (thrice && twice & ~three) return 6u << 26 | highest(thrice) << 13 | highest(twice & ~three);
  uint32_t run = straight(once);
  if (run) return 4u << 26 | run;
  if (thrice) return 3u << 26 | highest(thrice) << 13 | top(once & ~three, 2);
  uint32_t pairs = top(twice, 2);
  if (pairs & (pairs - 1)) return 2u << 26 | pairs << 13 | top(once & ~pairs, 1);
  return twice ? 1u << 26 | pairs << 13 | top(once & ~pairs, 3) : top(once, 5);
}
int main(void) {
  long kinds[9] = { 0 }, wins = 0; uint64_t sum = 0;
  for (int i = 0; i < 52; i++) deck[i] = (uint8_t)i;
  uint32_t last = 0;
  for (long n = 0; n < N; n++) {
    for (int i = 0; i < 7; i++) { uint32_t j = i + next() % (52 - i); uint8_t card = deck[j]; deck[j] = deck[i]; deck[i] = card; }
    uint32_t value = valueOf(deck);
    kinds[value >> 26]++; wins += value > last; sum = sum * 31 + value; last = value;
  }
  for (int i = 0; i < 9; i++) printf("%ld ", kinds[i]);
  printf("%ld %llu\n", wins, (unsigned long long)sum); return 0;
}
