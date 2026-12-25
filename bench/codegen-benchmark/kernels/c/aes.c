#include <stdint.h>
#include <stdio.h>
#define N 3000000
static uint8_t box[256];
static uint32_t tables[4][256], keys[44], seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static uint8_t twice(uint8_t x) { return (uint8_t)(x << 1 ^ (x & 128 ? 0x1B : 0)); }
static void prepare(void) {
  uint8_t p = 1, q = 1;
  do {
    p = p ^ twice(p);
    q ^= q << 1; q ^= q << 2; q ^= q << 4;
    if (q & 128) q ^= 9;
    uint32_t x = q * 257u;
    box[p] = (uint8_t)(q ^ x >> 7 ^ x >> 6 ^ x >> 5 ^ x >> 4 ^ 0x63);
  } while (p != 1);
  box[0] = 0x63;
  for (int i = 0; i < 256; i++) {
    uint8_t s = box[i], d = twice(s);
    uint32_t w = (uint32_t)d << 24 | (uint32_t)s << 16 | (uint32_t)s << 8 | (uint8_t)(d ^ s);
    for (int t = 0; t < 4; t++) { tables[t][i] = w; w = w >> 8 | w << 24; }
  }
}
static uint32_t boxes(uint32_t x) { return (uint32_t)box[x >> 24] << 24 | (uint32_t)box[x >> 16 & 255] << 16 | (uint32_t)box[x >> 8 & 255] << 8 | box[x & 255]; }
static void expand(const uint32_t *key) {
  uint8_t round = 1;
  for (int i = 0; i < 4; i++) keys[i] = key[i];
  for (int i = 4; i < 44; i++) {
    uint32_t w = keys[i - 1];
    if (i % 4 == 0) { w = boxes(w << 8 | w >> 24) ^ (uint32_t)round << 24; round = twice(round); }
    keys[i] = keys[i - 4] ^ w;
  }
}
static void encrypt(uint32_t *b) {
  uint32_t s0 = b[0] ^ keys[0], s1 = b[1] ^ keys[1], s2 = b[2] ^ keys[2], s3 = b[3] ^ keys[3];
  for (int r = 4; r < 40; r += 4) {
    uint32_t t0 = tables[0][s0 >> 24] ^ tables[1][s1 >> 16 & 255] ^ tables[2][s2 >> 8 & 255] ^ tables[3][s3 & 255] ^ keys[r];
    uint32_t t1 = tables[0][s1 >> 24] ^ tables[1][s2 >> 16 & 255] ^ tables[2][s3 >> 8 & 255] ^ tables[3][s0 & 255] ^ keys[r + 1];
    uint32_t t2 = tables[0][s2 >> 24] ^ tables[1][s3 >> 16 & 255] ^ tables[2][s0 >> 8 & 255] ^ tables[3][s1 & 255] ^ keys[r + 2];
    uint32_t t3 = tables[0][s3 >> 24] ^ tables[1][s0 >> 16 & 255] ^ tables[2][s1 >> 8 & 255] ^ tables[3][s2 & 255] ^ keys[r + 3];
    s0 = t0; s1 = t1; s2 = t2; s3 = t3;
  }
  b[0] = ((uint32_t)box[s0 >> 24] << 24 | (uint32_t)box[s1 >> 16 & 255] << 16 | (uint32_t)box[s2 >> 8 & 255] << 8 | box[s3 & 255]) ^ keys[40];
  b[1] = ((uint32_t)box[s1 >> 24] << 24 | (uint32_t)box[s2 >> 16 & 255] << 16 | (uint32_t)box[s3 >> 8 & 255] << 8 | box[s0 & 255]) ^ keys[41];
  b[2] = ((uint32_t)box[s2 >> 24] << 24 | (uint32_t)box[s3 >> 16 & 255] << 16 | (uint32_t)box[s0 >> 8 & 255] << 8 | box[s1 & 255]) ^ keys[42];
  b[3] = ((uint32_t)box[s3 >> 24] << 24 | (uint32_t)box[s0 >> 16 & 255] << 16 | (uint32_t)box[s1 >> 8 & 255] << 8 | box[s2 & 255]) ^ keys[43];
}
int main(void) {
  static const uint32_t key[4] = {0x2B7E1516, 0x28AED2A6, 0xABF71588, 0x09CF4F3C};
  uint32_t check[4] = {0x6BC1BEE2, 0x2E409F96, 0xE93D7E11, 0x7393172A}, chain[4] = {0, 0, 0, 0};
  prepare(); expand(key); encrypt(check);
  for (int i = 0; i < N; i++) { for (int k = 0; k < 4; k++) chain[k] ^= next(); encrypt(chain); }
  uint64_t sum = 0;
  for (uint32_t i = 0; i < N; i++) { uint32_t b[4] = {1, 2, 3, i}; encrypt(b); sum = sum * 31 + (b[0] ^ b[1] ^ b[2] ^ b[3]); }
  printf("%u %u %llu\n", check[0], chain[0] ^ chain[1] ^ chain[2] ^ chain[3], (unsigned long long)sum);
}
