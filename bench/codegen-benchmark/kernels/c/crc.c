#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define N 32000000
static uint8_t data[N];
static uint32_t table[8][256], seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static uint32_t crc(const uint8_t *p, uint64_t n) {
  uint32_t c = 0xFFFFFFFFu;
  for (; n >= 8; p += 8, n -= 8) {
    uint32_t a, b;
    memcpy(&a, p, 4); memcpy(&b, p + 4, 4);
    a ^= c;
    c = table[7][a & 255] ^ table[6][(a >> 8) & 255] ^ table[5][(a >> 16) & 255] ^ table[4][a >> 24] ^
        table[3][b & 255] ^ table[2][(b >> 8) & 255] ^ table[1][(b >> 16) & 255] ^ table[0][b >> 24];
  }
  for (; n; p++, n--) c = (c >> 8) ^ table[0][(c ^ *p) & 255];
  return ~c;
}
int main(void) {
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t c = i;
    for (int k = 0; k < 8; k++) c = c & 1 ? (c >> 1) ^ 0xEDB88320u : c >> 1;
    table[0][i] = c;
  }
  for (int i = 0; i < 256; i++) for (int k = 1; k < 8; k++) table[k][i] = (table[k - 1][i] >> 8) ^ table[0][table[k - 1][i] & 255];
  for (int i = 0; i < N; i++) data[i] = (uint8_t)next();
  uint64_t sum = 0;
  for (uint64_t i = 0; i < 12; i++) sum = sum * 31 + crc(data + i, N - i * 3);
  printf("%llu\n", (unsigned long long)sum);
}
