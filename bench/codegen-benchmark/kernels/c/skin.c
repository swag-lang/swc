#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define N 40000
#define BONES 64
typedef struct { float m[3][4]; } Matrix;
typedef struct { float x, y, z; } Vec;
typedef struct { Vec at, normal; float weights[4]; uint8_t bones[4]; } Vertex;
static Vertex vertices[N];
static Matrix bones[BONES];
static Vec places[N], normals[N];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static float unit(void) { return (float)(next() & 0xFFFF) / 65536.0f; }
int main(void) {
  for (int i = 0; i < N; i++) {
    Vertex *v = &vertices[i];
    v->at.x = unit() * 2 - 1; v->at.y = unit() * 2 - 1; v->at.z = unit() * 2 - 1;
    v->normal.x = unit(); v->normal.y = unit(); v->normal.z = 1;
    float rest = 1;
    for (int k = 0; k < 4; k++) { v->bones[k] = next() % BONES; v->weights[k] = k == 3 ? rest : rest * unit(); rest -= v->weights[k]; }
  }
  double sum = 0;
  for (int frame = 0; frame < 150; frame++) {
    for (int b = 0; b < BONES; b++) {
      float angle = (float)((frame * 7 + b * 13) % 100) * 0.01f, c = 1 - angle * angle * 0.5f, s = angle - angle * angle * angle / 6;
      Matrix m = {{{c, -s, 0, angle}, {s, c, 0, angle * 0.5f}, {0, 0, 1, -angle}}};
      bones[b] = m;
    }
    /* Each vertex follows four bones, more or less. */
    for (int i = 0; i < N; i++) {
      const Vertex *v = &vertices[i];
      Matrix m;
      for (int r = 0; r < 3; r++) for (int c = 0; c < 4; c++)
        m.m[r][c] = bones[v->bones[0]].m[r][c] * v->weights[0] + bones[v->bones[1]].m[r][c] * v->weights[1]
                  + bones[v->bones[2]].m[r][c] * v->weights[2] + bones[v->bones[3]].m[r][c] * v->weights[3];
      Vec p = v->at, n = v->normal;
      places[i].x = m.m[0][0] * p.x + m.m[0][1] * p.y + m.m[0][2] * p.z + m.m[0][3];
      places[i].y = m.m[1][0] * p.x + m.m[1][1] * p.y + m.m[1][2] * p.z + m.m[1][3];
      places[i].z = m.m[2][0] * p.x + m.m[2][1] * p.y + m.m[2][2] * p.z + m.m[2][3];
      float x = m.m[0][0] * n.x + m.m[0][1] * n.y + m.m[0][2] * n.z;
      float y = m.m[1][0] * n.x + m.m[1][1] * n.y + m.m[1][2] * n.z;
      float z = m.m[2][0] * n.x + m.m[2][1] * n.y + m.m[2][2] * n.z;
      float scale = 1 / sqrtf(x * x + y * y + z * z);
      normals[i].x = x * scale; normals[i].y = y * scale; normals[i].z = z * scale;
    }
    for (int i = 0; i < N; i += 100) sum += places[i].x + normals[i].y;
  }
  printf("%ld\n", (long)(sum * 0.1 + 0.5)); return 0;
}
