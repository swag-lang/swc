#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define N 6000000
#define BANDS 4
typedef struct { float b0, b1, b2, a1, a2; } Band;
typedef struct { float x, y; } State;
static int16_t in[N * 2], out[N * 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static Band bandOf(float at, float width, float gain) {
  float w = 6.2831853f * at / 48000, s = sinf(w) / (2 * width), a = powf(10, gain / 40), d = 1 + s / a;
  Band b = { (1 + s * a) / d, -2 * cosf(w) / d, (1 - s * a) / d, -2 * cosf(w) / d, (1 - s / a) / d };
  return b;
}
static float limit(float v) { return v < -1 ? -1 : v > 1 ? 1 : v; }
int main(void) {
  int level = 0;
  for (long i = 0; i < N * 2; i++) { level += (int)(next() % 4001) - 2000 - level / 16; in[i] = (int16_t)level; }
  Band bands[BANDS] = { bandOf(90, 0.8f, 5), bandOf(700, 1.2f, -4), bandOf(2500, 0.9f, 3), bandOf(9000, 0.7f, 6) };
  State states[2][BANDS] = { 0 };
  for (long i = 0; i < N; i++)
    for (int c = 0; c < 2; c++) {
      float v = in[i * 2 + c] / 32768.0f;
      for (int k = 0; k < BANDS; k++) {
        const Band *b = &bands[k]; State *s = &states[c][k];
        float y = b->b0 * v + s->x;
        s->x = b->b1 * v - b->a1 * y + s->y;
        s->y = b->b2 * v - b->a2 * y;
        v = y;
      }
      v = limit(v * 1.5f);
      out[i * 2 + c] = (int16_t)((v - v * v * v / 3) * 32767);
    }
  long loud = 0; double energy = 0;
  for (long i = 0; i < N * 2; i++) { double v = out[i] / 32768.0; energy += v * v; loud += out[i] > 12000 || out[i] < -12000; }
  printf("%ld %.0f\n", loud / 1000, energy / 1000); return 0;
}
