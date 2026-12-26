#include <stdio.h>
#include <stdint.h>
#define W 640
#define H 480
#define MAX 1280
static uint8_t from[W * H * 4], to[MAX * 960 * 4];
int main(void) {
  uint32_t seed = 12345, sum = 0;
  for (int i = 0; i < W * H * 4; i++) { seed = seed * 1664525u + 1013904223u; from[i] = (uint8_t)((i >> 4) + (seed >> 28)); }
  for (int turn = 0; turn < 16; turn++) {
    int w = 800 + turn * 32, h = 600 + turn * 24;
    /* Each pixel mixes the four around its place, with weights on 8 bits. */
    for (int y = 0; y < h; y++) {
      int fy = (int)((int64_t)y * ((H - 1) << 8) / h), y0 = fy >> 8, wy = fy & 255;
      const uint8_t *a = from + y0 * W * 4, *b = a + W * 4;
      uint8_t *out = to + y * w * 4;
      int stepx = ((W - 1) << 16) / w, fx = 0;
      for (int x = 0; x < w; x++, fx += stepx) {
        int x0 = (fx >> 16) * 4, wx = (fx >> 8) & 255;
        for (int c = 0; c < 4; c++) {
          int top = a[x0 + c] * (256 - wx) + a[x0 + 4 + c] * wx;
          int low = b[x0 + c] * (256 - wx) + b[x0 + 4 + c] * wx;
          out[x * 4 + c] = (uint8_t)((top * (256 - wy) + low * wy + 32768) >> 16);
        }
      }
    }
    for (int i = 0; i < w * h * 4; i += 997) sum = sum * 31 + to[i];
  }
  printf("%u\n", sum); return 0;
}
