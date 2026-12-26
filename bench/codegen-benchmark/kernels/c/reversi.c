#include <stdio.h>
#include <stdint.h>
typedef uint64_t u64;
static long nodes = 0;
static const u64 INNER = 0x7E7E7E7E7E7E7E7Eull;
static u64 moves_of(u64 own, u64 other) {
  /* The empty places at the end of a row of stones of the other player that starts next to one of ours. */
  static const int steps[4] = {1, 8, 7, 9};
  u64 result = 0, empty = ~(own | other);
  for (int d = 0; d < 4; d++) {
    int s = steps[d];
    u64 mask = s == 8 ? other : other & INNER;
    u64 up = mask & (own << s), down = mask & (own >> s);
    for (int i = 0; i < 5; i++) { up |= mask & (up << s); down |= mask & (down >> s); }
    result |= (up << s) | (down >> s);
  }
  return result & empty;
}
static u64 flips_of(u64 own, u64 other, int place) {
  static const int steps[4] = {1, 8, 7, 9};
  u64 stone = 1ull << place, result = 0;
  for (int d = 0; d < 4; d++) {
    int s = steps[d];
    u64 mask = s == 8 ? other : other & INNER;
    u64 row = 0, at = (stone << s) & mask;
    while (at) { row |= at; at <<= s; if (at & own) { result |= row; break; } at &= mask; }
    row = 0; at = (stone >> s) & mask;
    while (at) { row |= at; at >>= s; if (at & own) { result |= row; break; } at &= mask; }
  }
  return result;
}
static int value_of(u64 own, u64 other) {
  const u64 corners = 0x8100000000000081ull;
  int result = __builtin_popcountll(moves_of(own, other)) - __builtin_popcountll(moves_of(other, own));
  result += 8 * (__builtin_popcountll(own & corners) - __builtin_popcountll(other & corners));
  return result * 4 + __builtin_popcountll(own) - __builtin_popcountll(other);
}
static int search(u64 own, u64 other, int depth, int alpha, int beta, int passed) {
  nodes++;
  if (depth == 0) return value_of(own, other);
  u64 moves = moves_of(own, other);
  if (!moves) {
    if (passed) return 1000 * (__builtin_popcountll(own) - __builtin_popcountll(other));
    return -search(other, own, depth - 1, -beta, -alpha, 1);
  }
  while (moves) {
    int place = __builtin_ctzll(moves);
    moves &= moves - 1;
    u64 flips = flips_of(own, other, place);
    int score = -search(other ^ flips, own ^ flips ^ (1ull << place), depth - 1, -beta, -alpha, 0);
    if (score > alpha) { alpha = score; if (alpha >= beta) break; }
  }
  return alpha;
}
int main(void) {
  u64 own = 0x0000000810000000ull, other = 0x0000001008000000ull;
  uint32_t seed = 12345;
  long sum = 0;
  for (int turn = 0; turn < 24; turn++) {
    u64 moves = moves_of(own, other);
    if (!moves) { u64 t = own; own = other; other = t; continue; }
    int score = search(own, other, 7, -100000, 100000, 0);
    sum = sum * 31 + score;
    /* Any move, so that the boards differ. */
    seed = seed * 1664525u + 1013904223u;
    int skip = (seed >> 8) % __builtin_popcountll(moves);
    while (skip--) moves &= moves - 1;
    int place = __builtin_ctzll(moves);
    u64 flips = flips_of(own, other, place), t = own ^ flips ^ (1ull << place);
    own = other ^ flips; other = t;
  }
  printf("%ld %ld\n", nodes, sum); return 0;
}
