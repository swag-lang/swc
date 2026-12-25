#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define W 1024
#define H 1024
static uint8_t order[512];
static float height[W * H];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static float fade(float t) { return t * t * t * (t * (t * 6 - 15) + 10); }
static float mix(float a, float b, float t) { return a + t * (b - a); }
static float slope(int hash, float x, float y) {
  int h = hash & 7;
  float u = h < 4 ? x : y, v = h < 4 ? y : x;
  return ((h & 1) != 0 ? -u : u) + ((h & 2) != 0 ? -2 * v : 2 * v);
}
static float noise(float x, float y) {
  float fx = floorf(x), fy = floorf(y);
  int cx = (int)fx & 255, cy = (int)fy & 255;
  float dx = x - fx, dy = y - fy, u = fade(dx), v = fade(dy);
  int a = order[cx] + cy, b = order[cx + 1] + cy;
  return mix(mix(slope(order[a], dx, dy), slope(order[b], dx - 1, dy), u),
             mix(slope(order[a + 1], dx, dy - 1), slope(order[b + 1], dx - 1, dy - 1), u), v);
}
int main(void) {
  for (int i = 0; i < 256; i++) order[i] = (uint8_t)i;
  for (int i = 255; i > 0; i--) { int k = (int)(next() % (uint32_t)(i + 1)); uint8_t t = order[i]; order[i] = order[k]; order[k] = t; }
  for (int i = 0; i < 256; i++) order[i + 256] = order[i];
  double total = 0; long high = 0;
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
    float sum = 0, size = 1, scale = 0.0078125f;
    for (int octave = 0; octave < 6; octave++) {
      sum += noise((float)(x - 300) * scale + 0.37f, (float)(y - 500) * scale + 0.71f) * size;
      size *= 0.5f; scale *= 2;
    }
    height[(long)y * W + x] = sum;
  }
  for (long i = 0; i < W * H; i++) { total += height[i] * height[i]; if (height[i] > 0) high++; }
  printf("%ld %ld\n", (long)(total / 1000), high / 1000); return 0;
}
