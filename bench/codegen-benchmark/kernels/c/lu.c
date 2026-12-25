#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define N 1000
static double m[N][N], b[N], x[N];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
int main(void) {
  for (long i = 0; i < N; i++) { b[i] = 0; for (long j = 0; j < N; j++) { m[i][j] = next() / 16777216.0 - 0.5; b[i] += m[i][j]; } }
  uint64_t h = 0;
  for (long k = 0; k < N; k++) {
    long p = k;
    for (long i = k + 1; i < N; i++) if (fabs(m[i][k]) > fabs(m[p][k])) p = i;
    h = h * 31 + (uint64_t)p;
    if (p != k) { for (long j = k; j < N; j++) { double t = m[k][j]; m[k][j] = m[p][j]; m[p][j] = t; } double t = b[k]; b[k] = b[p]; b[p] = t; }
    for (long i = k + 1; i < N; i++) { double f = m[i][k] / m[k][k]; for (long j = k; j < N; j++) m[i][j] -= f * m[k][j]; b[i] -= f * b[k]; }
  }
  for (long i = N - 1; i >= 0; i--) { double s = b[i]; for (long j = i + 1; j < N; j++) s -= m[i][j] * x[j]; x[i] = s / m[i][i]; }
  long right = 0; for (long i = 0; i < N; i++) right += fabs(x[i] - 1) < 1e-6;
  printf("%llu %ld\n", (unsigned long long)h, right); return 0;
}
