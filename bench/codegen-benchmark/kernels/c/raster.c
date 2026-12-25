#include <stdio.h>
#include <stdint.h>
#define W 1024
#define H 768
typedef struct { float x, y, z; } Point;
typedef struct { Point a, b, c; uint32_t color; } Triangle;
static float depth[W * H];
static uint32_t color[W * H];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
/* In sixteenths, for the edges to be exact. */
static float number(uint32_t limit) { return (float)(int)(next() % (limit * 16)) * 0.0625f; }
static float edge(Point a, Point b, float x, float y) { return (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x); }
static float least(float a, float b) { return a < b ? a : b; }
static float most(float a, float b) { return a > b ? a : b; }
static long draw(const Triangle *t) {
  Point a = t->a, b = t->b, c = t->c;
  float area = edge(a, b, c.x, c.y);
  if (area == 0) return 0;
  if (area < 0) { Point s = b; b = c; c = s; area = -area; }
  int x0 = (int)most(0, least(a.x, least(b.x, c.x))), x1 = (int)least(W - 1, most(a.x, most(b.x, c.x)));
  int y0 = (int)most(0, least(a.y, least(b.y, c.y))), y1 = (int)least(H - 1, most(a.y, most(b.y, c.y)));
  long drawn = 0; float scale = 1 / area;
  for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++) {
    float px = (float)x + 0.5f, py = (float)y + 0.5f;
    float u = edge(b, c, px, py), v = edge(c, a, px, py), w = edge(a, b, px, py);
    if (u < 0 || v < 0 || w < 0) continue;
    float z = (u * a.z + v * b.z + w * c.z) * scale;
    long at = (long)y * W + x;
    if (z < depth[at]) { depth[at] = z; color[at] = t->color + (uint32_t)(int)(u * scale * 63); drawn++; }
  }
  return drawn;
}
int main(void) {
  long drawn = 0; uint64_t sum = 0;
  for (int frame = 0; frame < 6; frame++) {
    for (long i = 0; i < W * H; i++) { depth[i] = 1e9f; color[i] = 0; }
    for (int i = 0; i < 6000; i++) {
      uint32_t size = 10 + next() % 90;
      float x = number(W), y = number(H), z = number(100);
      float bx = number(size), by = number(size), bz = number(10), cx = number(size), cy = number(size), cz = number(10);
      Triangle t = {{x, y, z}, {x + bx, y + by, z + bz}, {x - cx, y + cy, z + cz}, next() & 0xC0C0C0};
      drawn += draw(&t);
    }
    for (long i = 0; i < W * H; i++) sum = sum * 31 + color[i];
  }
  printf("%ld %llu\n", drawn, (unsigned long long)sum); return 0;
}
