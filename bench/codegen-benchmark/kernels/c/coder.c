#include <stdio.h>
#include <stdint.h>
#define N 3000000
static uint8_t text[N], packed[N * 2], back[N];
static uint16_t odds[256][256];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
typedef struct { uint64_t low; uint32_t range, left; uint8_t held; long at; } Encoder;
typedef struct { uint32_t range, code; long at; } Decoder;
static void reset(void) { for (int i = 0; i < 256; i++) for (int j = 0; j < 256; j++) odds[i][j] = 1024; }
static void shift(Encoder *e) {
  if ((uint32_t)e->low < 0xFF000000u || e->low >> 32) {
    uint8_t carry = (uint8_t)(e->low >> 32), held = e->held;
    do { packed[e->at++] = (uint8_t)(held + carry); held = 0xFF; } while (--e->left);
    e->held = (uint8_t)(e->low >> 24);
  }
  e->left++; e->low = (e->low & 0x00FFFFFF) << 8;
}
static void put(Encoder *e, uint16_t *odd, int bit) {
  uint32_t bound = (e->range >> 11) * *odd;
  if (!bit) { e->range = bound; *odd += (2048 - *odd) >> 5; }
  else { e->low += bound; e->range -= bound; *odd -= *odd >> 5; }
  while (e->range < 1u << 24) { e->range <<= 8; shift(e); }
}
static int get(Decoder *d, uint16_t *odd) {
  uint32_t bound = (d->range >> 11) * *odd; int bit;
  if (d->code < bound) { d->range = bound; *odd += (2048 - *odd) >> 5; bit = 0; }
  else { d->code -= bound; d->range -= bound; *odd -= *odd >> 5; bit = 1; }
  while (d->range < 1u << 24) { d->range <<= 8; d->code = d->code << 8 | packed[d->at++]; }
  return bit;
}
int main(void) {
  static const char words[] = "the quick brown fox jumps over a lazy dog and then runs to the river, where it drinks. ";
  long from = 0;
  for (long i = 0; i < N; i++) { if (next() % 9 == 0) from = next() % 87; text[i] = (uint8_t)words[from]; from = from == 86 ? 0 : from + 1; }
  Encoder e = { 0, 0xFFFFFFFFu, 1, 0, 0 };
  reset();
  uint8_t last = 0;
  for (long i = 0; i < N; i++) {
    uint32_t node = 1;
    for (int k = 7; k >= 0; k--) { int bit = text[i] >> k & 1; put(&e, &odds[last][node], bit); node = node * 2 + bit; }
    last = text[i];
  }
  for (int i = 0; i < 5; i++) shift(&e);
  Decoder d = { 0xFFFFFFFFu, 0, 1 };
  for (int i = 0; i < 4; i++) d.code = d.code << 8 | packed[d.at++];
  reset(); last = 0;
  for (long i = 0; i < N; i++) {
    uint32_t node = 1;
    while (node < 256) node = node * 2 + get(&d, &odds[last][node]);
    back[i] = last = (uint8_t)node;
  }
  long wrong = 0; uint64_t sum = 0;
  for (long i = 0; i < N; i++) wrong += back[i] != text[i];
  for (long i = 0; i < e.at; i++) sum = sum * 31 + packed[i];
  printf("%ld %ld %llu\n", e.at, wrong, (unsigned long long)sum); return 0;
}
