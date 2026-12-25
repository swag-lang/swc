#include <stdint.h>
#include <stdio.h>
#define W 2000
#define H 1500
static uint8_t image[H][W], out[H][W];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static uint8_t low(uint8_t a, uint8_t b) { return a < b ? a : b; }
static uint8_t high(uint8_t a, uint8_t b) { return a < b ? b : a; }
static void order(uint8_t *a, uint8_t *b) { uint8_t t = low(*a, *b); *b = high(*a, *b); *a = t; }
int main(void) {
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) image[y][x] = (uint8_t)(next() % 8 == 0 ? next() : (uint32_t)(x + y) / 4);
  for (int pass = 0; pass < 20; pass++) {
    for (int y = 1; y < H - 1; y++) for (int x = 1; x < W - 1; x++) {
      uint8_t a = image[y - 1][x - 1], b = image[y - 1][x], c = image[y - 1][x + 1];
      uint8_t d = image[y][x - 1], e = image[y][x], f = image[y][x + 1];
      uint8_t g = image[y + 1][x - 1], h = image[y + 1][x], i = image[y + 1][x + 1];
      order(&a, &b); order(&b, &c); order(&a, &b);
      order(&d, &e); order(&e, &f); order(&d, &e);
      order(&g, &h); order(&h, &i); order(&g, &h);
      uint8_t most = high(high(a, d), g), least = low(low(c, f), i);
      order(&b, &e); e = low(e, h); e = high(b, e);
      order(&most, &least); e = low(e, least);
      out[y][x] = high(most, e);
    }
    for (int y = 1; y < H - 1; y++) for (int x = 1; x < W - 1; x++) image[y][x] = out[y][x];
  }
  uint64_t sum = 0;
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) sum = sum * 31 + image[y][x];
  printf("%llu\n", (unsigned long long)sum);
}
