#include <stdio.h>
#include <stdint.h>
#define N 8000000
static uint8_t text[N * 4], again[N * 4];
static uint16_t units[N * 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static long encode(uint8_t *to, long at, uint32_t c) {
  if (c < 0x80) { to[at] = (uint8_t)c; return at + 1; }
  if (c < 0x800) { to[at] = (uint8_t)(0xC0 | c >> 6); to[at + 1] = (uint8_t)(0x80 | (c & 63)); return at + 2; }
  if (c < 0x10000) {
    to[at] = (uint8_t)(0xE0 | c >> 12); to[at + 1] = (uint8_t)(0x80 | (c >> 6 & 63)); to[at + 2] = (uint8_t)(0x80 | (c & 63)); return at + 3;
  }
  to[at] = (uint8_t)(0xF0 | c >> 18); to[at + 1] = (uint8_t)(0x80 | (c >> 12 & 63));
  to[at + 2] = (uint8_t)(0x80 | (c >> 6 & 63)); to[at + 3] = (uint8_t)(0x80 | (c & 63)); return at + 4;
}
typedef struct { uint32_t code; int32_t size; } Letter;
static Letter decode(const uint8_t *from, long at, long end) {
  Letter bad = {0xFFFD, 1};
  uint32_t a = from[at];
  if (a < 0x80) { Letter r = {a, 1}; return r; }
  if (a < 0xC2 || a > 0xF4) return bad;
  int size = a < 0xE0 ? 2 : a < 0xF0 ? 3 : 4;
  if (at + size > end) return bad;
  uint32_t code = a & (0x7Fu >> size);
  for (int i = 1; i < size; i++) {
    uint32_t b = from[at + i];
    if ((b & 0xC0) != 0x80) return bad;
    code = code << 6 | (b & 63);
  }
  if ((size == 3 && code < 0x800) || (size == 4 && code < 0x10000) || (code >= 0xD800 && code < 0xE000) || code > 0x10FFFF) return bad;
  Letter r = {code, size}; return r;
}
int main(void) {
  long size = 0;
  for (long i = 0; i < N; i++) {
    uint32_t kind = i % 64 < 40 ? 0 : next() % 16, c = next();
    size = encode(text, size, kind < 8 ? 32 + c % 95 : kind < 12 ? 0x400 + c % 256 : kind < 15 ? 0x4E00 + c % 20000 : 0x1F600 + c % 80);
  }
  for (long i = 0; i < 1000; i++) text[next() % (uint32_t)size] = 0xFF;
  uint64_t sum = 0; long count = 0, bad = 0, length = 0;
  for (long at = 0; at < size;) {
    Letter l = decode(text, at, size);
    at += l.size; bad += l.code == 0xFFFD;
    if (l.code < 0x10000) units[count++] = (uint16_t)l.code;
    else { units[count++] = (uint16_t)(0xD7C0 + (l.code >> 10)); units[count++] = (uint16_t)(0xDC00 | (l.code & 0x3FF)); }
  }
  for (long i = 0; i < count;) {
    uint32_t c = units[i++];
    if (c >= 0xD800 && c < 0xDC00) c = ((c - 0xD7C0) << 10) + (units[i++] - 0xDC00u);
    length = encode(again, length, c);
  }
  for (long i = 0; i < length; i++) sum = sum * 31 + again[i];
  printf("%ld %ld %ld %ld %llu\n", size, count, bad, length, (unsigned long long)sum); return 0;
}
