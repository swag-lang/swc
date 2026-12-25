#include <stdint.h>
#include <stdio.h>
#define N 900
static int32_t dist[N][N];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
int main(void) {
  for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) dist[i][j] = i == j ? 0 : next() % 16 == 0 ? (int32_t)(1 + next() % 1000) : 1000000;
  for (int k = 0; k < N; k++)
    for (int i = 0; i < N; i++) {
      int32_t d = dist[i][k];
      if (d == 1000000) continue;
      for (int j = 0; j < N; j++) if (d + dist[k][j] < dist[i][j]) dist[i][j] = d + dist[k][j];
    }
  int64_t sum = 0; int32_t most = 0;
  for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) { sum += dist[i][j]; if (dist[i][j] > most) most = dist[i][j]; }
  printf("%lld %d\n", (long long)sum, most);
}
