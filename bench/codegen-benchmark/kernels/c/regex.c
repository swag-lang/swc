#include <stdio.h>
#include <stdint.h>
#include <string.h>
#define N 4000000
static uint8_t text[N + 1];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
/* Letters, '.', ranges such as [a-f], and '*', '+' and '?' after one of them. */
typedef struct { const char *at; int size; } Item;
static Item itemOf(const char *p) { Item it = {p, 1}; if (*p == '[') { while (p[it.size - 1] != ']') it.size++; } return it; }
static int accepts(Item it, uint8_t c) {
  if (c == 0) return 0;
  if (*it.at == '.') return c != '\n';
  if (*it.at != '[') return (uint8_t)*it.at == c;
  for (int i = 1; i < it.size - 1; i++) {
    if (it.at[i + 1] == '-' && i + 2 < it.size - 1) { if (c >= (uint8_t)it.at[i] && c <= (uint8_t)it.at[i + 2]) return 1; i += 2; }
    else if ((uint8_t)it.at[i] == c) return 1;
  }
  return 0;
}
/* Returns the length of the match, or -1. */
static long match(const char *p, const uint8_t *s) {
  if (*p == 0) return 0;
  Item it = itemOf(p); char many = p[it.size];
  if (many == '*' || many == '+' || many == '?') {
    long most = 0, least = many == '+', limit = many == '?' ? 1 : 1000;
    while (most < limit && accepts(it, s[most])) most++;
    for (; most >= least; most--) { long rest = match(p + it.size + 1, s + most); if (rest >= 0) return most + rest; }
    return -1;
  }
  if (!accepts(it, *s)) return -1;
  long rest = match(p + it.size, s + 1);
  return rest < 0 ? -1 : rest + 1;
}
int main(void) {
  static const char Letters[] = "etaoin shrdlu.,\n0123456789@ab";
  for (long i = 0; i < N; i++) text[i] = Letters[next() % (sizeof(Letters) - 1)];
  static const char *Patterns[6] = {"[a-z]+@[a-z]+", "th?e", "[0-9]+\\.[0-9]*", "a.*b", "s[aeiou]+n?t", "[0-9][0-9][0-9]+ [a-z]"};
  uint64_t sum = 0; long found = 0;
  for (int p = 0; p < 6; p++) for (long i = 0; i < N;) {
    long size = match(Patterns[p], text + i);
    if (size > 0) { found++; sum = sum * 31 + (uint64_t)(i ^ size); i += size; } else i++;
  }
  printf("%ld %llu\n", found, (unsigned long long)sum); return 0;
}
