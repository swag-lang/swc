#include <stdint.h>
#include <stdio.h>
#define ROWS 600000
static uint8_t text[ROWS * 64];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static const char *const Names[8] = {"paris", "oslo", "rome", "lisbon", "\"new, york\"", "kyoto", "lima", "cairo"};
static uint64_t put(uint64_t at, uint32_t x) {
  uint8_t digits[10]; int n = 0;
  do { digits[n++] = (uint8_t)('0' + x % 10); x /= 10; } while (x);
  while (n) text[at++] = digits[--n];
  return at;
}
typedef struct { const uint8_t *p; uint64_t size; } Field;
static Field field(const uint8_t **from) {
  const uint8_t *p = *from; Field f = {p, 0};
  if (*p == '"') { p++; f.p = p; while (*p != '"') p++; f.size = (uint64_t)(p - f.p); p++; }
  else { while (*p != ',' && *p != '\n') p++; f.size = (uint64_t)(p - f.p); }
  *from = p + 1;
  return f;
}
static int64_t whole(Field f) {
  int64_t x = 0; uint64_t i = f.p[0] == '-';
  for (; i < f.size; i++) x = x * 10 + (f.p[i] - '0');
  return f.p[0] == '-' ? -x : x;
}
static double real(Field f) {
  double x = 0, scale = 1; int part = 0;
  for (uint64_t i = 0; i < f.size; i++) { if (f.p[i] == '.') { part = 1; continue; } x = x * 10 + (f.p[i] - '0'); if (part) scale *= 10; }
  return x / scale;
}
int main(void) {
  uint64_t at = 0;
  for (uint32_t i = 0; i < ROWS; i++) {
    at = put(at, i); text[at++] = ',';
    for (const char *s = Names[next() % 8]; *s; s++) text[at++] = (uint8_t)*s;
    text[at++] = ',';
    if (next() % 4 == 0) text[at++] = '-';
    at = put(at, next() % 100000); text[at++] = ',';
    at = put(at, next() % 1000); text[at++] = '.'; at = put(at, 10 + next() % 90); text[at++] = '\n';
  }
  int64_t total[256] = {0}, count[256] = {0}; double price = 0; uint64_t ids = 0;
  for (int pass = 0; pass < 8; pass++) {
    const uint8_t *p = text, *end = text + at;
    while (p < end) {
      Field id = field(&p), name = field(&p), amount = field(&p), cost = field(&p);
      uint32_t h = 0;
      for (uint64_t i = 0; i < name.size; i++) h = h * 33 + name.p[i];
      int64_t n = whole(amount);
      ids += (uint64_t)whole(id); total[h & 255] += n; count[h & 255]++;
      price += (double)n * real(cost);
    }
  }
  uint64_t sum = ids;
  for (int i = 0; i < 256; i++) sum = sum * 31 + (uint64_t)(total[i] ^ count[i]);
  printf("%llu %.0f\n", (unsigned long long)sum, price);
}
