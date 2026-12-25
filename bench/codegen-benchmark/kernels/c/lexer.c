#include <stdio.h>
#include <stdint.h>
#include <string.h>
#define N 24000000
#define NAMES 16384
enum { NAME, KEYWORD, NUMBER, TEXT, SIGN, KINDS };
typedef struct { int32_t kind, first, size; } Token;
static uint8_t source[N + 64];
static Token tokens[N / 2];
static struct { uint32_t hash; int32_t first, size, count; } names[NAMES];
static const char *keywords[12] = {"if", "else", "while", "for", "return", "func", "var", "let", "struct", "enum", "break", "continue"};
static const char *signs = "+-*/=<>(){}[];,.";
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static long put(long at, const char *s) { while (*s) source[at++] = (uint8_t)*s++; return at; }
static long write(void) {
  long at = 0;
  while (at < N - 64) {
    uint32_t kind = next() % 16;
    if (kind < 6) {
      uint32_t name = next() % 3000; source[at++] = (uint8_t)('a' + name % 26);
      for (uint32_t i = 0; i < 2 + name % 7; i++) source[at++] = (uint8_t)('a' + (name * (i + 3) >> 2) % 26);
      if ((name & 3) == 0) { source[at++] = '_'; source[at++] = (uint8_t)('0' + name % 10); }
    } else if (kind < 8) at = put(at, keywords[next() % 12]);
    else if (kind < 10) { uint32_t digits = 1 + next() % 6; for (uint32_t i = 0; i < digits; i++) source[at++] = (uint8_t)('0' + next() % 10); }
    else if (kind == 10) { source[at++] = '"'; for (uint32_t i = next() % 12; i > 0; i--) at = put(at, i == 5 ? "\\\"" : "x"); source[at++] = '"'; }
    else if (kind == 11 && next() % 4 == 0) { at = put(at, "// a comment, until the end"); source[at++] = '\n'; }
    else source[at++] = (uint8_t)signs[next() % 16];
    if (next() % 3 != 0 || kind < 10) source[at++] = next() % 8 == 0 ? '\n' : ' ';
  }
  source[at] = 0; return at;
}
static int isLetter(uint8_t c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'; }
static int isDigit(uint8_t c) { return c >= '0' && c <= '9'; }
static int isKeyword(const uint8_t *s, int size) {
  for (int i = 0; i < 12; i++) {
    const char *k = keywords[i]; int n = 0;
    while (n < size && k[n] != 0 && (uint8_t)k[n] == s[n]) n++;
    if (n == size && k[n] == 0) return 1;
  }
  return 0;
}
static void count(uint32_t hash, int first, int size) {
  uint32_t at = hash % NAMES;
  while (names[at].size != 0) {
    if (names[at].hash == hash && names[at].size == size && memcmp(source + names[at].first, source + first, (size_t)size) == 0) { names[at].count++; return; }
    at = (at + 1) % NAMES;
  }
  names[at].hash = hash; names[at].first = first; names[at].size = size; names[at].count = 1;
}
int main(void) {
  write();
  long made = 0, lines = 0; int at = 0; uint64_t numbers = 0;
  for (;;) {
    uint8_t c = source[at];
    if (c == 0) break;
    if (c == ' ') { at++; continue; }
    if (c == '\n') { lines++; at++; continue; }
    int first = at, kind = SIGN;
    if (isLetter(c)) {
      uint32_t hash = 2166136261u;
      while (isLetter(source[at]) || isDigit(source[at])) { hash = (hash ^ source[at]) * 16777619u; at++; }
      kind = isKeyword(source + first, at - first) ? KEYWORD : NAME;
      if (kind == NAME) count(hash, first, at - first);
    } else if (isDigit(c)) {
      uint64_t v = 0;
      while (isDigit(source[at])) { v = v * 10 + (uint64_t)(source[at] - '0'); at++; }
      numbers += v; kind = NUMBER;
    } else if (c == '"') {
      at++;
      while (source[at] != '"') at += source[at] == '\\' ? 2 : 1;
      at++; kind = TEXT;
    } else if (c == '/' && source[at + 1] == '/') {
      while (source[at] != 0 && source[at] != '\n') at++;
      continue;
    } else at++;
    Token t = {kind, first, at - first}; tokens[made++] = t;
  }
  long kinds[KINDS] = {0}; uint64_t sum = 0; long distinct = 0;
  for (long i = 0; i < made; i++) { kinds[tokens[i].kind]++; sum = sum * 31 + (uint64_t)(tokens[i].first + tokens[i].size); }
  for (int i = 0; i < NAMES; i++) if (names[i].size != 0) { distinct++; sum += (uint64_t)names[i].count * names[i].hash; }
  printf("%ld %ld %ld %ld %ld %ld %ld %llu %llu\n", lines, kinds[0], kinds[1], kinds[2], kinds[3], kinds[4], distinct, (unsigned long long)numbers, (unsigned long long)sum);
  return 0;
}
