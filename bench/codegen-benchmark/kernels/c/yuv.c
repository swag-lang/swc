#include <stdio.h>
#include <stdint.h>
#define W 1280
#define H 720
static uint8_t image[W * H * 4], back[W * H * 4], luma[W * H], blue[W * H / 4], red[W * H / 4];
static uint8_t clamp(int32_t x) { return x < 0 ? 0 : x > 255 ? 255 : (uint8_t)x; }
static void split(void) {
  for (long y = 0; y < H; y++) for (long x = 0; x < W; x++) {
    const uint8_t *p = &image[(y * W + x) * 4];
    luma[y * W + x] = (uint8_t)((66 * p[0] + 129 * p[1] + 25 * p[2] + 128) / 256 + 16);
  }
  for (long y = 0; y < H / 2; y++) for (long x = 0; x < W / 2; x++) {
    const uint8_t *p = &image[(y * W + x) * 8], *q = p + W * 4;
    int32_t r = p[0] + p[4] + q[0] + q[4], g = p[1] + p[5] + q[1] + q[5], b = p[2] + p[6] + q[2] + q[6];
    blue[y * W / 2 + x] = (uint8_t)(((-38 * r - 74 * g + 112 * b + 512) >> 10) + 128);
    red[y * W / 2 + x] = (uint8_t)(((112 * r - 94 * g - 18 * b + 512) >> 10) + 128);
  }
}
static void join(void) {
  for (long y = 0; y < H; y++) for (long x = 0; x < W; x++) {
    long half = y / 2 * (W / 2) + x / 2;
    int32_t c = 298 * (luma[y * W + x] - 16) + 128, d = blue[half] - 128, e = red[half] - 128;
    uint8_t *p = &back[(y * W + x) * 4];
    p[0] = clamp((c + 409 * e) >> 8); p[1] = clamp((c - 100 * d - 208 * e) >> 8); p[2] = clamp((c + 516 * d) >> 8); p[3] = 255;
  }
}
int main(void) {
  for (long i = 0; i < W * H; i++) {
    image[i * 4] = (uint8_t)(i * 3); image[i * 4 + 1] = (uint8_t)(i / W + i); image[i * 4 + 2] = (uint8_t)(i * i >> 8); image[i * 4 + 3] = 255;
  }
  uint64_t sum = 0;
  for (int round = 0; round < 60; round++) {
    split(); join();
    for (long i = round; i < W * H * 4; i += 997) sum = sum * 31 + back[i];
    image[round * 5000] ^= 255;
  }
  printf("%llu\n", (unsigned long long)sum); return 0;
}
