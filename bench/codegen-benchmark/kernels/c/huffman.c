#include <stdio.h>
#include <stdint.h>
#define N 8000000
typedef struct { uint32_t weight; int32_t zero, one; } Node;
static uint8_t text[N], packed[N + 8], back[N];
static Node nodes[511];
static uint64_t codes[256];
static uint32_t sizes[256];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }

/* Joins the two lightest trees until one is left, and returns it. */
static int32_t plant(void) {
  int32_t live[256], count = 0, used = 256;
  for (long i = 0; i < N; i++) nodes[text[i]].weight++;
  for (int32_t i = 0; i < 256; i++) { nodes[i].zero = nodes[i].one = -1; if (nodes[i].weight) live[count++] = i; }
  while (count > 1) {
    int32_t pair[2];
    for (int k = 0; k < 2; k++) {
      int32_t least = 0;
      for (int32_t i = 1; i < count; i++) if (nodes[live[i]].weight < nodes[live[least]].weight) least = i;
      pair[k] = live[least]; live[least] = live[--count];
    }
    nodes[used] = (Node){nodes[pair[0]].weight + nodes[pair[1]].weight, pair[0], pair[1]}; live[count++] = used++;
  }
  return live[0];
}
static void name(int32_t at, uint64_t code, uint32_t size) {
  if (nodes[at].zero < 0) { codes[at] = code; sizes[at] = size; return; }
  name(nodes[at].zero, code, size + 1); name(nodes[at].one, code | (uint64_t)1 << size, size + 1);
}
static long encode(void) {
  uint64_t bits = 0; uint32_t held = 0; long o = 0;
  for (long i = 0; i < N; i++) {
    bits |= codes[text[i]] << held; held += sizes[text[i]];
    while (held >= 8) { packed[o++] = (uint8_t)bits; bits >>= 8; held -= 8; }
  }
  if (held) packed[o++] = (uint8_t)bits;
  return o;
}
static void decode(int32_t root) {
  long bit = 0;
  for (long i = 0; i < N; i++) {
    int32_t at = root;
    while (nodes[at].zero >= 0) { at = packed[bit >> 3] >> (bit & 7) & 1 ? nodes[at].one : nodes[at].zero; bit++; }
    back[i] = (uint8_t)at;
  }
}
int main(void) {
  for (long i = 0; i < N; i++) { uint32_t v = next() % 256; text[i] = (uint8_t)(v * (next() % 256) * v >> 16); }
  int32_t root = plant(); name(root, 0, 0);
  long size = encode(); decode(root);
  uint32_t h = 2166136261u; for (long i = 0; i < size; i++) h = (h ^ packed[i]) * 16777619u;
  int ok = 1; for (long i = 0; i < N; i++) if (text[i] != back[i]) ok = 0;
  printf("%ld %u %d\n", size, h, ok); return 0;
}
