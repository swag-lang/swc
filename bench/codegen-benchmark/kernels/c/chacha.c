#include <stdio.h>
#include <stdint.h>
#define N (1 << 20)
static uint8_t text[N];
static uint32_t rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }
static void quarter(uint32_t *x, int a, int b, int c, int d) {
  x[a] += x[b]; x[d] = rotl(x[d] ^ x[a], 16);
  x[c] += x[d]; x[b] = rotl(x[b] ^ x[c], 12);
  x[a] += x[b]; x[d] = rotl(x[d] ^ x[a], 8);
  x[c] += x[d]; x[b] = rotl(x[b] ^ x[c], 7);
}
static void encrypt(uint32_t *state) {
  for (long at = 0; at < N; at += 64) {
    uint32_t x[16];
    for (int i = 0; i < 16; i++) x[i] = state[i];
    for (int i = 0; i < 10; i++) {
      quarter(x, 0, 4, 8, 12); quarter(x, 1, 5, 9, 13); quarter(x, 2, 6, 10, 14); quarter(x, 3, 7, 11, 15);
      quarter(x, 0, 5, 10, 15); quarter(x, 1, 6, 11, 12); quarter(x, 2, 7, 8, 13); quarter(x, 3, 4, 9, 14);
    }
    for (int i = 0; i < 16; i++) {
      uint32_t word = x[i] + state[i];
      text[at + i * 4] ^= (uint8_t)word; text[at + i * 4 + 1] ^= (uint8_t)(word >> 8);
      text[at + i * 4 + 2] ^= (uint8_t)(word >> 16); text[at + i * 4 + 3] ^= (uint8_t)(word >> 24);
    }
    state[12]++;
  }
}
int main(void) {
  uint32_t state[16] = {0x61707865, 0x3320646e, 0x79622d32, 0x6b206574};
  for (int i = 4; i < 12; i++) state[i] = 0x03020100u + (uint32_t)(i - 4) * 0x04040404u;
  for (long i = 0; i < N; i++) text[i] = (uint8_t)(i * 7 + (i >> 9));
  for (int round = 0; round < 80; round++) { state[13] = (uint32_t)round; encrypt(state); }
  uint64_t sum = 0;
  for (long i = 0; i < N; i++) sum = sum * 31 + text[i];
  printf("%u %llu\n", state[12], (unsigned long long)sum); return 0;
}
