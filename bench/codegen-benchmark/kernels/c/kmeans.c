#include <stdio.h>
#include <stdint.h>
#define N 200000
#define D 8
#define K 16
static double points[N][D], centers[K][D], sums[K][D];
static long counts[K];
static int group[N];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static double distance(const double *a, const double *b) { double s = 0; for (int i = 0; i < D; i++) { double d = a[i] - b[i]; s += d * d; } return s; }
int main(void) {
  for (long i = 0; i < N; i++) { long home = next() % 23; for (int d = 0; d < D; d++) points[i][d] = (double)((home * (d + 3)) % 29) * 8 + (double)(next() % 1000) * 0.03125; }
  for (int k = 0; k < K; k++) for (int d = 0; d < D; d++) centers[k][d] = points[k * 1000][d];
  long moved = 0; int rounds = 0; double total = 0;
  for (; rounds < 30; rounds++) {
    for (int k = 0; k < K; k++) { counts[k] = 0; for (int d = 0; d < D; d++) sums[k][d] = 0; }
    long changes = 0; total = 0;
    for (long i = 0; i < N; i++) {
      int best = 0; double least = distance(points[i], centers[0]);
      for (int k = 1; k < K; k++) { double s = distance(points[i], centers[k]); if (s < least) { least = s; best = k; } }
      if (group[i] != best) { group[i] = best; changes++; }
      counts[best]++; total += least;
      for (int d = 0; d < D; d++) sums[best][d] += points[i][d];
    }
    for (int k = 0; k < K; k++) if (counts[k]) for (int d = 0; d < D; d++) centers[k][d] = sums[k][d] / (double)counts[k];
    moved += changes;
    if (changes == 0) break;
  }
  uint64_t sum = 0; for (long i = 0; i < N; i++) sum = sum * 31 + (uint64_t)group[i];
  printf("%d %ld %ld %llu\n", rounds, moved, (long)(total / 1000), (unsigned long long)sum); return 0;
}
