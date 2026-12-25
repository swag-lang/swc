#include <stdio.h>
#include <stdint.h>
#define ITEMS 1500
#define ROOM 100000
static int32_t best[ROOM + 1], weight[ITEMS], value[ITEMS];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
int main(void) {
  for (int i = 0; i < ITEMS; i++) { weight[i] = (int32_t)(next() % 400) + 20; value[i] = weight[i] * 3 + (int32_t)(next() % 200); }
  for (int i = 0; i < ITEMS; i++)
    for (int room = ROOM; room >= weight[i]; room--) {
      int32_t with = best[room - weight[i]] + value[i];
      if (with > best[room]) best[room] = with;
    }
  uint64_t sum = 0;
  for (int i = 0; i <= ROOM; i++) sum = sum * 31 + (uint64_t)best[i];
  printf("%d %llu\n", best[ROOM], (unsigned long long)sum); return 0;
}
