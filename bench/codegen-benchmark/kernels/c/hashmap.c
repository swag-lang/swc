#include <stdio.h>
#include <stdint.h>
#define SLOTS (1L << 20)
typedef struct { uint64_t key; uint64_t value; } Entry;
static Entry entries[SLOTS];
static long used;
static uint64_t state = 88172645463325252u;
static uint64_t next(void) { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state; }
static long home(uint64_t key) { return (long)(key * 0x9E3779B97F4A7C15u >> 44); }
/* Zero is not a key. */
static long find(uint64_t key) { long i = home(key); while (entries[i].key != 0 && entries[i].key != key) i = (i + 1) & (SLOTS - 1); return i; }
static void add(uint64_t key, uint64_t value) { long i = find(key); if (entries[i].key == 0) { entries[i].key = key; entries[i].value = 0; used++; } entries[i].value += value; }
static int erase(uint64_t key) {
  long i = find(key); if (entries[i].key == 0) return 0;
  long hole = i;
  for (;;) {
    i = (i + 1) & (SLOTS - 1); if (entries[i].key == 0) break;
    long h = home(entries[i].key);
    if (((i - h) & (SLOTS - 1)) >= ((i - hole) & (SLOTS - 1))) { entries[hole] = entries[i]; hole = i; }
  }
  entries[hole].key = 0; used--; return 1;
}
int main(void) {
  uint64_t sum = 0; long hits = 0, gone = 0;
  for (long i = 0; i < 12000000; i++) {
    uint64_t r = next(), key = (r >> 20) % 1000000 + 1, what = r & 7;
    if (what < 3) add(key, r & 255);
    else if (what < 7) { Entry *e = &entries[find(key)]; if (e->key != 0) { hits++; sum += e->value * (uint64_t)i; } }
    else gone += erase(key);
  }
  printf("%ld %ld %ld %llu\n", used, hits, gone, (unsigned long long)sum); return 0;
}
