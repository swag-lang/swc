#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define BALLS 20000
#define RAYS 250000
typedef struct { float x, y, z; } V;
typedef struct { V center; float radius; } Ball;
typedef struct { V low, high; int32_t left, first, count; } Node;
static Ball balls[BALLS];
static Node nodes[BALLS * 2];
static int32_t made = 0;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static float number(uint32_t limit) { return (float)(int)(next() % (limit * 16)) * 0.0625f; }
static float least(float a, float b) { return a < b ? a : b; }
static float most(float a, float b) { return a > b ? a : b; }
static float along(V v, int axis) { return axis == 0 ? v.x : axis == 1 ? v.y : v.z; }
static void build(int32_t at, int32_t first, int32_t count) {
  V low = {1e9f, 1e9f, 1e9f}, high = {-1e9f, -1e9f, -1e9f};
  for (int32_t i = first; i < first + count; i++) {
    Ball *b = &balls[i];
    low.x = least(low.x, b->center.x - b->radius); high.x = most(high.x, b->center.x + b->radius);
    low.y = least(low.y, b->center.y - b->radius); high.y = most(high.y, b->center.y + b->radius);
    low.z = least(low.z, b->center.z - b->radius); high.z = most(high.z, b->center.z + b->radius);
  }
  Node *n = &nodes[at]; n->low = low; n->high = high; n->first = first; n->count = count; n->left = 0;
  if (count <= 4) return;
  float x = high.x - low.x, y = high.y - low.y, z = high.z - low.z;
  int axis = x > y ? (x > z ? 0 : 2) : (y > z ? 1 : 2);
  int32_t middle = first + count / 2, from = first, to = first + count - 1;
  while (from < to) {
    float pivot = along(balls[(from + to) / 2].center, axis); int32_t i = from, k = to;
    while (i <= k) {
      while (along(balls[i].center, axis) < pivot) i++;
      while (along(balls[k].center, axis) > pivot) k--;
      if (i <= k) { Ball t = balls[i]; balls[i] = balls[k]; balls[k] = t; i++; k--; }
    }
    if (middle <= k) to = k; else if (middle >= i) from = i; else break;
  }
  int32_t left = made; made += 2; n->left = left;
  build(left, first, middle - first); build(left + 1, middle, first + count - middle);
}
static float enter(const Node *n, V from, V inverse, float limit) {
  float x0 = (n->low.x - from.x) * inverse.x, x1 = (n->high.x - from.x) * inverse.x;
  float y0 = (n->low.y - from.y) * inverse.y, y1 = (n->high.y - from.y) * inverse.y;
  float z0 = (n->low.z - from.z) * inverse.z, z1 = (n->high.z - from.z) * inverse.z;
  float near = most(most(least(x0, x1), least(y0, y1)), most(least(z0, z1), 0));
  float far = least(least(most(x0, x1), most(y0, y1)), least(most(z0, z1), limit));
  return near <= far ? near : 1e30f;
}
static float trace(V from, V way) {
  V inverse = {1 / way.x, 1 / way.y, 1 / way.z};
  int32_t stack[64], top = 0; float found = 1e30f;
  if (enter(&nodes[0], from, inverse, found) == 1e30f) return found;
  int32_t at = 0;
  for (;;) {
    const Node *n = &nodes[at];
    if (n->left == 0) {
      for (int32_t i = n->first; i < n->first + n->count; i++) {
        const Ball *s = &balls[i];
        V d = {s->center.x - from.x, s->center.y - from.y, s->center.z - from.z};
        float b = d.x * way.x + d.y * way.y + d.z * way.z;
        float r = b * b - (d.x * d.x + d.y * d.y + d.z * d.z) + s->radius * s->radius;
        if (r < 0) continue;
        float t = b - sqrtf(r);
        if (t > 0 && t < found) found = t;
      }
    } else {
      int32_t a = n->left, b = a + 1;
      float da = enter(&nodes[a], from, inverse, found), db = enter(&nodes[b], from, inverse, found);
      if (db < da) { int32_t t = a; a = b; b = t; float d = da; da = db; db = d; }
      if (da != 1e30f) { if (db != 1e30f) stack[top++] = b; at = a; continue; }
    }
    if (top == 0) return found;
    at = stack[--top];
  }
}
int main(void) {
  for (int i = 0; i < BALLS; i++) { float x = number(1000), y = number(1000), z = number(1000); Ball b = {{x, y, z}, number(8) + 1}; balls[i] = b; }
  made = 1; build(0, 0, BALLS);
  long hits = 0; double total = 0;
  for (int i = 0; i < RAYS; i++) {
    float x = number(1000), y = number(1000), dx = number(200) - 100, dy = number(200) - 100, dz = 200;
    float size = 1 / sqrtf(dx * dx + dy * dy + dz * dz);
    V from = {x, y, -10}, way = {dx * size + 1e-6f, dy * size + 1e-6f, dz * size};
    float t = trace(from, way);
    if (t != 1e30f) { hits++; total += t; }
  }
  printf("%d %ld %ld\n", made, hits / 1000, (long)(total / 1000000)); return 0;
}
