#include <stdio.h>
#include <string.h>
#define N 1024
static float now[N][N], before[N][N], after[N][N];
int main(void) {
  now[N / 2][N / 2] = 1000; now[N / 3][N / 4] = 500;
  memcpy(before, now, sizeof now);
  for (int step = 0; step < 300; step++) {
    for (int y = 1; y < N - 1; y++)
      for (int x = 1; x < N - 1; x++) {
        float sum = now[y - 1][x] + now[y + 1][x] + now[y][x - 1] + now[y][x + 1] - 4 * now[y][x];
        after[y][x] = (2 * now[y][x] - before[y][x] + 0.25f * sum) * 0.999f;
      }
    memcpy(before, now, sizeof now);
    memcpy(now, after, sizeof now);
  }
  double total = 0;
  for (int y = 0; y < N; y++) for (int x = 0; x < N; x++) total += now[y][x] * now[y][x];
  printf("%lld\n", (long long)(total * 100));
}
