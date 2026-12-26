#include <stdio.h>
#include <math.h>
#define W 96
#define H 96
typedef struct { float x, y, z; } Vec;
typedef struct { Vec at, old; float weight; } Knot;
typedef struct { int a, b; float length; } Link;
static Knot knots[W * H];
static Link links[W * H * 4];
static int count = 0;
static void join(int a, int b, float length) { links[count].a = a; links[count].b = b; links[count++].length = length; }
int main(void) {
  for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
    Knot *k = &knots[y * W + x];
    k->at.x = x * 0.1f; k->at.y = 0; k->at.z = y * 0.1f; k->old = k->at;
    k->weight = y == 0 && x % 8 == 0 ? 0.0f : 1.0f;
    if (x > 0) join(y * W + x - 1, y * W + x, 0.1f);
    if (y > 0) join(y * W - W + x, y * W + x, 0.1f);
    if (x > 0 && y > 0) { join(y * W - W + x - 1, y * W + x, 0.14142136f); join(y * W - W + x, y * W + x - 1, 0.14142136f); }
  }
  for (int step = 0; step < 100; step++) {
    /* Each knot goes on, and falls. */
    for (int i = 0; i < W * H; i++) {
      Knot *k = &knots[i];
      if (k->weight == 0) continue;
      Vec old = k->at;
      k->at.x += (k->at.x - k->old.x) * 0.99f;
      k->at.y += (k->at.y - k->old.y) * 0.99f - 0.002f;
      k->at.z += (k->at.z - k->old.z) * 0.99f;
      k->old = old;
    }
    for (int turn = 0; turn < 8; turn++)
      for (int i = 0; i < count; i++) {
        Knot *a = &knots[links[i].a], *b = &knots[links[i].b];
        float dx = b->at.x - a->at.x, dy = b->at.y - a->at.y, dz = b->at.z - a->at.z;
        float length = sqrtf(dx * dx + dy * dy + dz * dz), weight = a->weight + b->weight;
        if (weight == 0 || length == 0) continue;
        float push = (length - links[i].length) / (length * weight), pa = push * a->weight, pb = push * b->weight;
        a->at.x += dx * pa; a->at.y += dy * pa; a->at.z += dz * pa;
        b->at.x -= dx * pb; b->at.y -= dy * pb; b->at.z -= dz * pb;
      }
    /* A ball stops the knots. */
    for (int i = 0; i < W * H; i++) {
      Vec *p = &knots[i].at;
      float dx = p->x - 4.8f, dy = p->y + 3.0f, dz = p->z - 4.0f, far = dx * dx + dy * dy + dz * dz;
      if (far < 4.0f && knots[i].weight > 0) {
        float scale = 2.0f / sqrtf(far);
        p->x = 4.8f + dx * scale; p->y = -3.0f + dy * scale; p->z = 4.0f + dz * scale;
      }
    }
  }
  double low = 0;
  for (int i = 0; i < W * H; i++) low += knots[i].at.y;
  printf("%d %ld\n", count, (long)(-low / (W * H) * 10 + 0.5)); return 0;
}
