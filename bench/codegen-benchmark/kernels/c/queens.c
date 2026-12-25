#include <stdio.h>
#include <stdint.h>
static long place(uint32_t all, uint32_t columns, uint32_t left, uint32_t right) {
  if (columns == all) return 1;
  long count = 0;
  for (uint32_t free = all & ~(columns | left | right); free; free &= free - 1) {
    uint32_t bit = free & (0 - free);
    count += place(all, columns | bit, (left | bit) << 1, (right | bit) >> 1);
  }
  return count;
}
int main(int argc, char **argv) { (void)argv; printf("%ld\n", place((1u << (13 + argc)) - 1, 0, 0, 0)); return 0; }
