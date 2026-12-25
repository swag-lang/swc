#include <stdint.h>
#include <stdio.h>
#define WORDS 200000
#define NODES 1200000
typedef struct { int32_t next[26]; int32_t count; } Node;
static Node nodes[NODES];
static int32_t made = 1;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static int32_t word(uint8_t *into) {
  int32_t size = 2 + (int32_t)(next() % 6);
  for (int32_t i = 0; i < size; i++) into[i] = (uint8_t)('a' + (next() % 26) * (next() % 26) / 26);
  into[size] = 0;
  return size;
}
static void add(const uint8_t *s) {
  int32_t at = 0;
  for (; *s; s++) {
    int32_t *to = &nodes[at].next[*s - 'a'];
    if (!*to) *to = made++;
    at = *to;
  }
  nodes[at].count++;
}
static int32_t find(const uint8_t *s) {
  int32_t at = 0;
  for (; *s; s++) { at = nodes[at].next[*s - 'a']; if (!at) return 0; }
  return nodes[at].count;
}
static int64_t total(int32_t at, int32_t depth) {
  int64_t sum = (int64_t)nodes[at].count * depth;
  for (int32_t i = 0; i < 26; i++) if (nodes[at].next[i]) sum += total(nodes[at].next[i], depth + 1);
  return sum;
}
int main(void) {
  uint8_t text[16]; int64_t found = 0, size = 0;
  for (int32_t i = 0; i < WORDS; i++) { size += word(text); add(text); }
  for (int32_t i = 0; i < WORDS * 8; i++) { word(text); found += find(text); }
  int64_t sum = 0;
  for (int32_t i = 0; i < 4; i++) sum += total(0, i);
  printf("%d %lld %lld %lld\n", made, (long long)found, (long long)size, (long long)sum);
}
