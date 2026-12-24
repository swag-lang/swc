#include <stdio.h>
#include <stdint.h>
#define WIDTH 1920
#define HEIGHT 1080
typedef struct { uint8_t r, g, b, a; } Pixel;
static Pixel image[WIDTH * HEIGHT], other[WIDTH * HEIGHT];
static long clamp(long v, long most) { return v < 0 ? 0 : v > most ? most : v; }
/* Five weights that add to 16, along `step`. */
static void blur(Pixel *to, const Pixel *from, long width, long height, long dx, long dy) {
  static const uint32_t weights[5] = {1, 4, 6, 4, 1};
  for (long y = 0; y < height; y++) for (long x = 0; x < width; x++) {
    uint32_t r = 8, g = 8, b = 8, a = 8;
    for (long k = 0; k < 5; k++) { Pixel p = from[clamp(y + (k - 2) * dy, height - 1) * width + clamp(x + (k - 2) * dx, width - 1)]; r += p.r * weights[k]; g += p.g * weights[k]; b += p.b * weights[k]; a += p.a * weights[k]; }
    Pixel q = {(uint8_t)(r >> 4), (uint8_t)(g >> 4), (uint8_t)(b >> 4), (uint8_t)(a >> 4)}; to[y * width + x] = q;
  }
}
/* Mixes `from` over `to` as a window over another one. */
static void mix(Pixel *to, const Pixel *from, long count) {
  for (long i = 0; i < count; i++) {
    uint32_t a = from[i].a, n = 255 - a;
    to[i].r = (uint8_t)((from[i].r * a + to[i].r * n + 127) / 255); to[i].g = (uint8_t)((from[i].g * a + to[i].g * n + 127) / 255);
    to[i].b = (uint8_t)((from[i].b * a + to[i].b * n + 127) / 255); to[i].a = (uint8_t)(a + to[i].a * n / 255);
  }
}
int main(void) {
  uint32_t s = 1; for (long i = 0; i < WIDTH * HEIGHT; i++) { s = s * 1664525u + 1013904223u; Pixel p = {(uint8_t)(s >> 24), (uint8_t)(s >> 16), (uint8_t)(i >> 3), (uint8_t)(i / WIDTH)}; image[i] = p; }
  for (int r = 0; r < 6; r++) { blur(other, image, WIDTH, HEIGHT, 1, 0); blur(image, other, WIDTH, HEIGHT, 0, 1); mix(image, other, WIDTH * HEIGHT); }
  uint64_t h = 1469598103934665603u; for (long i = 0; i < WIDTH * HEIGHT; i++) { h = (h ^ (image[i].r | (uint32_t)image[i].g << 8 | (uint32_t)image[i].b << 16 | (uint32_t)image[i].a << 24)) * 1099511628211u; }
  printf("%llu\n", (unsigned long long)h); return 0;
}
