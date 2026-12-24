#include <stdio.h>
#include <stdint.h>
#define SIDE 1024
#define CELLS (SIDE * SIDE)
static uint8_t cost[CELLS];
static uint32_t best[CELLS];
static uint64_t heap[4 * CELLS];     /* Distance in the high half, cell in the low one */
static long count;
static void push(uint64_t v) {
  long i = count++;
  while (i > 0) { long up = (i - 1) >> 1; if (heap[up] <= v) break; heap[i] = heap[up]; i = up; }
  heap[i] = v;
}
static uint64_t pop(void) {
  uint64_t top = heap[0], v = heap[--count]; long i = 0;
  for (;;) {
    long k = 2 * i + 1; if (k >= count) break;
    if (k + 1 < count && heap[k + 1] < heap[k]) k++;
    if (heap[k] >= v) break;
    heap[i] = heap[k]; i = k;
  }
  heap[i] = v; return top;
}
static void visit(long cell, uint32_t from) { if (cost[cell] == 0) return; uint32_t d = from + cost[cell]; if (d < best[cell]) { best[cell] = d; push((uint64_t)d << 32 | (uint64_t)cell); } }
static uint32_t search(long start, long goal) {
  for (long i = 0; i < CELLS; i++) best[i] = 0xFFFFFFFFu;
  count = 0; best[start] = 0; push((uint64_t)start);
  while (count > 0) {
    uint64_t v = pop(); uint32_t d = (uint32_t)(v >> 32); long cell = (long)(v & 0xFFFFFFFFu);
    if (cell == goal) return d;
    if (d > best[cell]) continue;
    long x = cell & (SIDE - 1);
    if (x > 0) visit(cell - 1, d);
    if (x < SIDE - 1) visit(cell + 1, d);
    if (cell >= SIDE) visit(cell - SIDE, d);
    if (cell < CELLS - SIDE) visit(cell + SIDE, d);
  }
  return 0;
}
int main(void) {
  uint32_t s = 7; for (long i = 0; i < CELLS; i++) { s = s * 1664525u + 1013904223u; uint32_t v = s >> 16; cost[i] = v % 4 == 0 ? 0 : (uint8_t)(1 + v % 9); }
  uint64_t sum = 0; long found = 0;
  for (long i = 0; i < 8; i++) { long start = 517 * SIDE + 13 + i * 40, goal = (60 + i * 110) * SIDE + 990 - i * 7; cost[start] = 1; cost[goal] = 1; uint32_t d = search(start, goal); sum = sum * 31 + d; found += d != 0; }
  printf("%llu %ld\n", (unsigned long long)sum, found); return 0;
}
