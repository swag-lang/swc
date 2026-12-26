#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define N 60000
#define PER 8
static double values[N * (PER * 2 + 1)], x[N], r[N], p[N], q[N];
static int32_t columns[N * (PER * 2 + 1)], starts[N + 1];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static void multiply(double *out, const double *in) {
  for (long i = 0; i < N; i++) {
    double sum = 0;
    for (long k = starts[i]; k < starts[i + 1]; k++) sum += values[k] * in[columns[k]];
    out[i] = sum;
  }
}
static double dot(const double *a, const double *b) { double sum = 0; for (long i = 0; i < N; i++) sum += a[i] * b[i]; return sum; }
int main(void) {
  /* Each place touches the ones at fixed distances on both sides, so the matrix is symmetric. */
  long far[PER], count = 0;
  for (int i = 0; i < PER; i++) far[i] = 1 + i * 37 + (long)(next() % 300) * i;
  for (long i = 0; i < N; i++) {
    starts[i] = (int32_t)count;
    for (int k = PER - 1; k >= 0; k--) if (i >= far[k]) { values[count] = -1.0 / (k + 1); columns[count++] = (int32_t)(i - far[k]); }
    values[count] = 5.6; columns[count++] = (int32_t)i;
    for (int k = 0; k < PER; k++) if (i + far[k] < N) { values[count] = -1.0 / (k + 1); columns[count++] = (int32_t)(i + far[k]); }
  }
  starts[N] = (int32_t)count;
  double total = 0;
  for (int round = 0; round < 4; round++) {
    for (long i = 0; i < N; i++) { x[i] = 0; r[i] = p[i] = (double)(next() % 1000) * 0.001; }
    double before = dot(r, r);
    for (int step = 0; step < 50; step++) {
      multiply(q, p);
      double a = before / dot(p, q);
      for (long i = 0; i < N; i++) { x[i] += a * p[i]; r[i] -= a * q[i]; }
      double after = dot(r, r), b = after / before;
      for (long i = 0; i < N; i++) p[i] = r[i] + b * p[i];
      before = after;
    }
    total += sqrt(dot(x, x));
  }
  printf("%ld %lld\n", count, (long long)(total * 100 + 0.5)); return 0;
}
