#include <stdio.h>
#include <stdint.h>
#define N 1000000
typedef struct { uint32_t key, value; float weight; } Item;
static Item items[N], other[N];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static void sort(Item *a, Item *b, long n) {
  if (n <= 12) {
    for (long i = 1; i < n; i++) {
      Item x = a[i]; long j = i;
      while (j > 0 && x.key < a[j - 1].key) { a[j] = a[j - 1]; j--; }
      a[j] = x;
    }
    return;
  }
  long half = n / 2;
  sort(a, b, half); sort(a + half, b, n - half);
  if (a[half - 1].key <= a[half].key) return;
  for (long i = 0; i < half; i++) b[i] = a[i];
  long i = 0, j = half, k = 0;
  while (i < half && j < n) { if (a[j].key < b[i].key) a[k++] = a[j++]; else a[k++] = b[i++]; }
  while (i < half) a[k++] = b[i++];
}
int main(void) {
  uint64_t sum = 0;
  for (int round = 0; round < 4; round++) {
    for (long i = 0; i < N; i++) { items[i].key = next() % 100000; items[i].value = (uint32_t)i; items[i].weight = (float)(i & 255); }
    sort(items, other, N);
    for (long i = 0; i < N; i++) sum = sum * 31 + (uint64_t)items[i].key * 7 + items[i].value + (uint64_t)items[i].weight;
  }
  printf("%llu\n", (unsigned long long)sum); return 0;
}
