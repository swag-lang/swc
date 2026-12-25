#include <stdint.h>
#include <stdio.h>
#define N 10
int main(void) {
  int32_t perm1[N], count[N], perm[N];
  int32_t most = 0, r = N; int64_t sum = 0, index = 0;
  for (int32_t i = 0; i < N; i++) perm1[i] = i;
  for (;;) {
    while (r != 1) { count[r - 1] = r; r--; }
    for (int32_t i = 0; i < N; i++) perm[i] = perm1[i];
    int32_t flips = 0;
    for (int32_t k = perm[0]; k != 0; k = perm[0]) {
      for (int32_t i = 0, j = k; i < j; i++, j--) { int32_t t = perm[i]; perm[i] = perm[j]; perm[j] = t; }
      flips++;
    }
    if (flips > most) most = flips;
    sum += index % 2 == 0 ? flips : -flips;
    for (;;) {
      if (r == N) { printf("%lld %d\n", (long long)sum, most); return 0; }
      int32_t first = perm1[0];
      for (int32_t i = 0; i < r; i++) perm1[i] = perm1[i + 1];
      perm1[r] = first;
      if (--count[r] > 0) break;
      r++;
    }
    index++;
  }
}
