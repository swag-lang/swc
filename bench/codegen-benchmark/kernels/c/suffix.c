#include <stdint.h>
#include <stdio.h>
#define N 200000
static uint8_t text[N];
static int32_t order[N], rank_[N], next_[N], counts[N + 256];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static void build(void) {
  int32_t kinds = 256;
  for (int32_t i = 0; i < kinds; i++) counts[i] = 0;
  for (int32_t i = 0; i < N; i++) { rank_[i] = text[i]; counts[text[i]]++; }
  for (int32_t i = 1; i < kinds; i++) counts[i] += counts[i - 1];
  for (int32_t i = N - 1; i >= 0; i--) order[--counts[rank_[i]]] = i;
  for (int32_t k = 1; k < N; k *= 2) {
    int32_t made = 0;
    for (int32_t i = N - k; i < N; i++) next_[made++] = i;
    for (int32_t i = 0; i < N; i++) if (order[i] >= k) next_[made++] = order[i] - k;
    for (int32_t i = 0; i < kinds; i++) counts[i] = 0;
    for (int32_t i = 0; i < N; i++) counts[rank_[i]]++;
    for (int32_t i = 1; i < kinds; i++) counts[i] += counts[i - 1];
    for (int32_t i = N - 1; i >= 0; i--) order[--counts[rank_[next_[i]]]] = next_[i];
    next_[order[0]] = 0;
    int32_t last = 0;
    for (int32_t i = 1; i < N; i++) {
      int32_t a = order[i - 1], b = order[i];
      int32_t x = a + k < N ? rank_[a + k] : -1, y = b + k < N ? rank_[b + k] : -1;
      if (rank_[a] != rank_[b] || x != y) last++;
      next_[b] = last;
    }
    for (int32_t i = 0; i < N; i++) rank_[i] = next_[i];
    kinds = last + 1;
    if (kinds == N) break;
  }
}
int main(void) {
  uint64_t sum = 0;
  for (int32_t round = 0; round < 12; round++) {
    for (int32_t i = 0; i < N; i++) text[i] = i >= 1000 && next() % 50 ? text[i - 1000 + next() % 2] : (uint8_t)('a' + next() % 4);
    build();
    int64_t common = 0; int32_t size = 0;
    for (int32_t i = 0; i < N; i++) {
      if (rank_[i] == 0) { size = 0; continue; }
      int32_t other = order[rank_[i] - 1];
      while (i + size < N && other + size < N && text[i + size] == text[other + size]) size++;
      common += size;
      if (size > 0) size--;
    }
    sum = sum * 31 + (uint64_t)common + (uint64_t)order[N / 2];
  }
  printf("%llu\n", (unsigned long long)sum);
}
