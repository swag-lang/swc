#include <stdint.h>
#include <stdio.h>
#define N 200000
#define ROUNDS 6
typedef struct { double x, y; } P;
static P points[N], hull[N + 1];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static int before(P a, P b) { return a.x < b.x || (a.x == b.x && a.y < b.y); }
static double turn(P o, P a, P b) { return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x); }
static void sift(int32_t from, int32_t size) {
  P held = points[from];
  for (;;) {
    int32_t kid = from * 2 + 1;
    if (kid >= size) break;
    if (kid + 1 < size && before(points[kid], points[kid + 1])) kid++;
    if (!before(held, points[kid])) break;
    points[from] = points[kid]; from = kid;
  }
  points[from] = held;
}
static void sort(void) {
  for (int32_t i = N / 2 - 1; i >= 0; i--) sift(i, N);
  for (int32_t i = N - 1; i > 0; i--) { P t = points[0]; points[0] = points[i]; points[i] = t; sift(0, i); }
}
int main(void) {
  double area = 0; int64_t corners = 0;
  for (int32_t round = 0; round < ROUNDS; round++) {
    for (int32_t i = 0; i < N; i++) {
      double x, y;
      do { x = (double)(int32_t)(next() % 200001) - 100000; y = (double)(int32_t)(next() % 200001) - 100000; } while (x * x + y * y > 1e10);
      points[i] = (P){x, y};
    }
    sort();
    int32_t size = 0;
    for (int32_t i = 0; i < N; i++) {
      while (size >= 2 && turn(hull[size - 2], hull[size - 1], points[i]) <= 0) size--;
      hull[size++] = points[i];
    }
    int32_t low = size + 1;
    for (int32_t i = N - 2; i >= 0; i--) {
      while (size >= low && turn(hull[size - 2], hull[size - 1], points[i]) <= 0) size--;
      hull[size++] = points[i];
    }
    for (int32_t i = 0; i + 1 < size; i++) area += hull[i].x * hull[i + 1].y - hull[i + 1].x * hull[i].y;
    corners += size - 1;
  }
  printf("%lld %.0f\n", (long long)corners, area / 2e6);
}
