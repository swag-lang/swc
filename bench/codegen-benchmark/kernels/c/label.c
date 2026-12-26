#include <stdio.h>
#include <stdint.h>
#include <string.h>
#define W 1024
#define H 1024
static uint8_t image[H][W]; static int32_t labels[H][W], parents[W * H / 2 + 2], sizes[W * H / 2 + 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static int32_t find(int32_t x) { while (parents[x] != x) { parents[x] = parents[parents[x]]; x = parents[x]; } return x; }
int main(void) {
  uint64_t sum = 0;
  for (int round = 0; round < 12; round++) {
    /* Noise, then each point takes the color of the most of its square of nine. */
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) image[y][x] = next() % 100 < 47 + (uint32_t)round % 6;
    for (int y = 1; y < H - 1; y++) for (int x = 1; x < W - 1; x++) {
      int n = 0;
      for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) n += image[y + j][x + i] & 1;
      image[y][x] |= (uint8_t)((n >= 5) << 1);
    }
    /* A first pass gives each point the label of a neighbour, and joins the labels that meet. */
    int32_t count = 1;
    for (int y = 1; y < H - 1; y++) for (int x = 1; x < W - 1; x++) {
      labels[y][x] = 0;
      if (!(image[y][x] & 2)) continue;
      int32_t up = labels[y - 1][x], left = labels[y][x - 1];
      if (up && left) {
        int32_t a = find(up), b = find(left);
        if (a < b) parents[b] = a; else parents[a] = b;
        labels[y][x] = a < b ? a : b;
      } else if (up || left) labels[y][x] = up ? up : left;
      else { parents[count] = count; labels[y][x] = count++; }
    }
    memset(sizes, 0, sizeof(sizes));
    for (int y = 1; y < H - 1; y++) for (int x = 1; x < W - 1; x++) if (labels[y][x]) sizes[find(labels[y][x])]++;
    int32_t areas = 0, largest = 0;
    for (int32_t i = 1; i < count; i++) if (sizes[i]) { areas++; if (sizes[i] > largest) largest = sizes[i]; }
    sum = sum * 31 + (uint64_t)areas * 1000003 + (uint64_t)largest;
  }
  printf("%llu\n", (unsigned long long)sum); return 0;
}
