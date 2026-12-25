#include <stdio.h>
#include <stdint.h>
typedef struct { uint16_t rows[9], columns[9], squares[9]; uint8_t cells[81]; long tries; } Board;
static const char *Puzzles[4] = {
  "800000000003600000070090200050007000000045700000100030001000068008500010090000400",
  "000000010400000000020000000000050407008000300001090000300400200050100000000806000",
  "000000907000420180000705026100904000050000040000507009920108000034059000507000000",
  "100007090030020008009600500005300900010080002600004000300000010040000007007000300"};
static int bits(uint32_t v) { int n = 0; while (v) { v &= v - 1; n++; } return n; }
static int lowest(uint32_t v) { int n = 0; while (!(v & 1)) { v >>= 1; n++; } return n; }
static void put(Board *b, int at, int digit) {
  uint16_t bit = 1u << digit; int r = at / 9, c = at % 9;
  b->rows[r] ^= bit; b->columns[c] ^= bit; b->squares[r / 3 * 3 + c / 3] ^= bit;
}
static uint32_t freeOf(const Board *b, int at) {
  int r = at / 9, c = at % 9;
  return ~(uint32_t)(b->rows[r] | b->columns[c] | b->squares[r / 3 * 3 + c / 3]) & 0x1FF;
}
static int solve(Board *b) {
  int best = -1, least = 10; uint32_t choices = 0;
  for (int at = 0; at < 81; at++) if (b->cells[at] == 0) {
    uint32_t f = freeOf(b, at); int n = bits(f);
    if (n < least) { least = n; best = at; choices = f; if (n < 2) break; }
  }
  if (best < 0) return 1;
  while (choices) {
    int digit = lowest(choices); choices &= choices - 1;
    b->tries++; b->cells[best] = digit + 1; put(b, best, digit);
    if (solve(b)) return 1;
    b->cells[best] = 0; put(b, best, digit);
  }
  return 0;
}
int main(void) {
  long tries = 0, solved = 0; uint64_t sum = 0;
  for (int round = 0; round < 120; round++) for (int p = 0; p < 4; p++) {
    Board b = {0};
    for (int i = 0; i < 81; i++) {
      int from = round & 1 ? 80 - i : i, digit = Puzzles[p][from] - '0';
      if (digit) digit = (digit + round) % 9 + 1;
      b.cells[i] = digit; if (digit) put(&b, i, digit - 1);
    }
    solved += solve(&b); tries += b.tries;
    for (int i = 0; i < 81; i++) sum = sum * 31 + b.cells[i];
  }
  printf("%ld %ld %llu\n", solved, tries, (unsigned long long)sum); return 0;
}
