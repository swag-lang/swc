#include <stdio.h>
#include <stdint.h>
#define MOST 40000000
static uint8_t doc[MOST];
static long size, at;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static void put(const char *s) { while (*s) doc[size++] = (uint8_t)*s++; }
static void put_number(uint32_t v) { uint8_t t[10]; int n = 0; do { t[n++] = (uint8_t)('0' + v % 10); v /= 10; } while (v); while (n) doc[size++] = t[--n]; }
static void put_word(void) { uint32_t n = 3 + next() % 9; doc[size++] = '"'; for (uint32_t i = 0; i < n; i++) { if (next() % 40 == 0) put("\\n"); else doc[size++] = (uint8_t)('a' + next() % 26); } doc[size++] = '"'; }

static void write_doc(void) {
  put("[");
  for (int i = 0; i < 200000; i++) {
    if (i) put(",\n");
    put("  {\"id\": "); put_number((uint32_t)i); put(", \"name\": "); put_word(); put(", \"tags\": [");
    uint32_t n = next() % 4; for (uint32_t k = 0; k < n; k++) { if (k) put(", "); put_word(); }
    put("], \"place\": [-"); put_number(next() % 1000); put("."); put_number(100 + next() % 900); put(", "); put_number(next() % 100); put(".5e2], \"on\": ");
    put(next() % 2 ? "true" : "false"); put(", \"next\": null}");
  }
  put("]\n");
}
static int64_t total; static uint32_t hash = 2166136261u; static long counts[6];
static const double tens[16] = {1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15};
static void blank(void) { while (doc[at] == ' ' || doc[at] == '\n' || doc[at] == '\t' || doc[at] == '\r') at++; }
static int expect(const char *s) { while (*s) if (doc[at++] != (uint8_t)*s++) return 0; return 1; }
static int text(void) {
  at++;
  for (;;) {
    uint8_t c = doc[at++];
    if (c == '"') return 1;
    if (c < ' ') return 0;
    if (c == '\\') { c = doc[at++]; if (c == 'n') c = '\n'; else if (c == 't') c = '\t'; else if (c != '"' && c != '\\') return 0; }
    hash = (hash ^ c) * 16777619u;
  }
}
static int number(void) {
  int minus = doc[at] == '-'; if (minus) at++;
  uint64_t v = 0; int scale = 0; if ((uint8_t)(doc[at] - '0') > 9) return 0;
  while ((uint8_t)(doc[at] - '0') <= 9) v = v * 10 + (uint64_t)(doc[at++] - '0');
  if (doc[at] == '.') { at++; while ((uint8_t)(doc[at] - '0') <= 9) { v = v * 10 + (uint64_t)(doc[at++] - '0'); scale--; } }
  if (doc[at] == 'e') { at++; int less = doc[at] == '-', e = 0; if (less) at++; while ((uint8_t)(doc[at] - '0') <= 9) e = e * 10 + (doc[at++] - '0'); scale += less ? -e : e; }
  if (scale < -15 || scale > 15) return 0;
  double d = scale < 0 ? (double)(int64_t)v / tens[-scale] : (double)(int64_t)v * tens[scale];
  total += (int64_t)((minus ? -d : d) * 100.0); return 1;
}
static int value(int depth) {
  if (depth > 64) return 0;
  blank();
  switch (doc[at]) {
  case '{': counts[0]++; at++; blank(); if (doc[at] == '}') { at++; return 1; }
    for (;;) { blank(); if (doc[at] != '"' || !text()) return 0; blank(); if (doc[at++] != ':' || !value(depth + 1)) return 0; blank(); uint8_t c = doc[at++]; if (c == '}') return 1; if (c != ',') return 0; }
  case '[': counts[1]++; at++; blank(); if (doc[at] == ']') { at++; return 1; }
    for (;;) { if (!value(depth + 1)) return 0; blank(); uint8_t c = doc[at++]; if (c == ']') return 1; if (c != ',') return 0; }
  case '"': counts[2]++; return text();
  case 't': counts[3]++; return expect("true");
  case 'f': counts[3]++; return expect("false");
  case 'n': counts[4]++; return expect("null");
  default: counts[5]++; return number();
  }
}
int main(void) {
  write_doc(); int ok = 1; for (int r = 0; r < 8; r++) { at = 0; ok &= value(0); }
  printf("%ld %lld %u %ld %ld %ld %ld %ld %ld %d\n", size, (long long)total, hash, counts[0], counts[1], counts[2], counts[3], counts[4], counts[5], ok); return 0;
}
