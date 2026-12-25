#include <stdio.h>
#include <stdint.h>
#define W 1024
#define H 1024
static uint8_t image[W * H], result[W * H];
static int32_t table[8][8], steps[64];
static uint8_t zigzag[64];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
/* Half the cosine of a / 16 of a half turn, times 4096. */
static int32_t cosine(int a) {
  static const int32_t c[9] = {2048, 2009, 1892, 1703, 1448, 1138, 784, 400, 0};
  a &= 31; return a <= 8 ? c[a] : a <= 16 ? -c[16 - a] : a <= 24 ? -c[a - 16] : c[32 - a];
}
static void forward(const uint8_t *from, int32_t *into) {
  int32_t half[64];
  for (int y = 0; y < 8; y++) for (int k = 0; k < 8; k++) {
    int32_t s = 0;
    for (int x = 0; x < 8; x++) s += (from[y * W + x] - 128) * table[k][x];
    half[y * 8 + k] = (s + 128) >> 8;
  }
  for (int x = 0; x < 8; x++) for (int k = 0; k < 8; k++) {
    int32_t s = 0;
    for (int y = 0; y < 8; y++) s += half[y * 8 + x] * table[k][y];
    into[k * 8 + x] = (s + 32768) >> 16;
  }
}
static void backward(const int32_t *from, uint8_t *into) {
  int32_t half[64];
  for (int x = 0; x < 8; x++) for (int y = 0; y < 8; y++) {
    int32_t s = 0;
    for (int k = 0; k < 8; k++) s += from[k * 8 + x] * table[k][y];
    half[y * 8 + x] = (s + 128) >> 8;
  }
  for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
    int32_t s = 0;
    for (int k = 0; k < 8; k++) s += half[y * 8 + k] * table[k][x];
    s = ((s + 32768) >> 16) + 128;
    into[y * W + x] = (uint8_t)(s < 0 ? 0 : s > 255 ? 255 : s);
  }
}
int main(void) {
  for (int k = 0; k < 8; k++) for (int x = 0; x < 8; x++) table[k][x] = k == 0 ? 1448 : cosine((2 * x + 1) * k);
  int at = 0;
  for (int d = 0; d < 15; d++) for (int i = 0; i <= d; i++) {
    int y = (d & 1) != 0 ? i : d - i, x = d - y;
    if (x < 8 && y < 8) zigzag[at++] = (uint8_t)(y * 8 + x);
  }
  for (int i = 0; i < 64; i++) steps[i] = 6 + (i / 8 + i % 8) * 4;
  int32_t level = 0;
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
    level += (int32_t)(next() % 17) - 8; level = level < -40 ? -40 : level > 40 ? 40 : level;
    image[y * W + x] = (uint8_t)(((x ^ y) & 127) + 64 + level);
  }
  uint64_t sum = 0, error = 0; long runs = 0, coded = 0;
  for (int round = 0; round < 8; round++) {
    for (int y = 0; y < H; y += 8) for (int x = 0; x < W; x += 8) {
      int32_t block[64], back[64];
      forward(image + y * W + x, block);
      int run = 0;
      for (int i = 0; i < 64; i++) {
        int k = zigzag[i];
        int32_t step = steps[k] + round * 2, v = block[k];
        int32_t q = (v < 0 ? v - step / 2 : v + step / 2) / step;
        back[k] = q * step;
        if (q == 0) { run++; continue; }
        sum = sum * 31 + (uint64_t)(int64_t)(q * 64 + run); runs += run; run = 0; coded++;
      }
      backward(back, result + y * W + x);
    }
    for (long i = 0; i < W * H; i++) { int32_t d = image[i] - result[i]; error += (uint64_t)(int64_t)(d * d); }
  }
  printf("%ld %ld %llu %llu\n", runs, coded, (unsigned long long)error, (unsigned long long)sum); return 0;
}
