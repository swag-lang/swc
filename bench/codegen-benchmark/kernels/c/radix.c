#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define N 4000000
typedef struct { uint32_t key, value; } Item;
static Item items[N], spare[N];
static uint32_t counts[4][256], seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static void sort(Item *from, Item *to) {
  memset(counts, 0, sizeof counts);
  for (int i = 0; i < N; i++) for (int p = 0; p < 4; p++) counts[p][(from[i].key >> (p * 8)) & 255]++;
  for (int p = 0; p < 4; p++) {
    uint32_t sum = 0;
    for (int d = 0; d < 256; d++) { uint32_t c = counts[p][d]; counts[p][d] = sum; sum += c; }
    for (int i = 0; i < N; i++) { uint32_t d = (from[i].key >> (p * 8)) & 255; to[counts[p][d]++] = from[i]; }
    Item *t = from; from = to; to = t;
  }
}
int main(void) {
  uint64_t sum = 0;
  for (int round = 0; round < 5; round++) {
    for (int i = 0; i < N; i++) { uint32_t high = next(); items[i].key = high << 12 ^ next(); items[i].value = i; }
    sort(items, spare);
    for (int i = 0; i < N; i++) sum = sum * 31 + (items[i].key ^ items[i].value);
  }
  printf("%llu\n", (unsigned long long)sum);
}
