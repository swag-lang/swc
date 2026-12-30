#include <stdio.h>
#include <math.h>
#define WIDTH 800
#define HEIGHT 600
#define BALLS 12
typedef struct { double x, y, z; } V;
typedef struct { V center; double radius; V color; double shine; } Ball;
typedef struct { int index; double t; } Hit;
static Ball balls[BALLS];
static V vec(double x, double y, double z) { V v = {x, y, z}; return v; }
static V add(V a, V b) { return vec(a.x + b.x, a.y + b.y, a.z + b.z); }
static V sub(V a, V b) { return vec(a.x - b.x, a.y - b.y, a.z - b.z); }
static V scale(V a, double s) { return vec(a.x * s, a.y * s, a.z * s); }
static double dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V unit(V a) { return scale(a, 1.0 / sqrt(dot(a, a))); }
static Hit trace(V from, V along) {
  Hit hit = {-1, 1e30};
  for (int i = 0; i < BALLS; i++) {
    V to = sub(balls[i].center, from); double b = dot(to, along), d = b * b - dot(to, to) + balls[i].radius * balls[i].radius;
    if (d < 0) continue;
    double root = sqrt(d), t = b - root; if (t < 1e-4) t = b + root;
    if (t >= 1e-4 && t < hit.t) { hit.index = i; hit.t = t; }
  }
  return hit;
}
static V shade(V from, V along, int depth) {
  Hit hit = trace(from, along);
  if (hit.index < 0) { double k = 0.5 * (along.y + 1.0); return vec(1.0 - 0.5 * k, 1.0 - 0.3 * k, 1.0); }
  const Ball *ball = &balls[hit.index]; V light = unit(vec(1.0, 2.0, -1.5));
  V place = add(from, scale(along, hit.t)), normal = scale(sub(place, ball->center), 1.0 / ball->radius);
  double lit = dot(normal, light); if (lit < 0 || trace(place, light).index >= 0) lit = 0;
  V color = scale(ball->color, 0.1 + 0.9 * lit);
  if (depth < 5 && ball->shine > 0) { V away = sub(along, scale(normal, 2.0 * dot(along, normal))); color = add(scale(color, 1.0 - ball->shine), scale(shade(place, unit(away), depth + 1), ball->shine)); }
  return color;
}
static long level(double c) { return c >= 1.0 ? 255 : (long)(c * 255.0); }
int main(void) {
  for (int i = 0; i < BALLS - 1; i++) { Ball b = {vec((i % 4) * 1.5 - 2.2, (i / 4) * 1.2 - 0.6, 4.0 + (i % 3) * 1.1), 0.6, vec(0.3 + 0.2 * (i % 4), 0.9 - 0.2 * (i % 3), 0.4 + 0.1 * (i % 5)), 0.15 * (i % 5)}; balls[i] = b; }
  Ball ground = {vec(0, -1001.2, 4), 1000, vec(0.7, 0.7, 0.6), 0.2}; balls[BALLS - 1] = ground;
  long sum = 0;
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) for (int s = 0; s < 4; s++) {
    double px = (x + (s & 1) * 0.5 - WIDTH / 2) / (double)HEIGHT, py = (HEIGHT / 2 - y - (s >> 1) * 0.5) / (double)HEIGHT;
    V c = shade(vec(0, 0.3, -2), unit(vec(px, py, 1.0)), 0); sum += level(c.x) + level(c.y) + level(c.z);
  }
  printf("%.0f\n", 10000.0 * (double)sum / (WIDTH * HEIGHT * 12)); return 0;
}
