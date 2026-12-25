#include <stdio.h>
#include <stdint.h>
#define W 1024
#define H 768
static uint8_t cells[2][H + 2][W + 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static void turn(uint8_t from[H + 2][W + 2], uint8_t to[H + 2][W + 2]) {
  for (long y = 1; y <= H; y++) for (long x = 1; x <= W; x++) {
    uint8_t n = from[y - 1][x - 1] + from[y - 1][x] + from[y - 1][x + 1] + from[y][x - 1] + from[y][x + 1]
              + from[y + 1][x - 1] + from[y + 1][x] + from[y + 1][x + 1];
    to[y][x] = n == 3 || (n == 2 && from[y][x]);
  }
}
int main(void) {
  for (long y = 1; y <= H; y++) for (long x = 1; x <= W; x++) cells[0][y][x] = next() >> 5 & 1;
  for (int i = 0; i < 100; i++) { turn(cells[0], cells[1]); turn(cells[1], cells[0]); }
  long count = 0; uint32_t h = 2166136261u;
  for (long y = 1; y <= H; y++) for (long x = 1; x <= W; x++) { count += cells[0][y][x]; h = (h ^ cells[0][y][x]) * 16777619u; }
  printf("%ld %u\n", count, h); return 0;
}
