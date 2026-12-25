#include <stdio.h>
#include <stdint.h>
#include <math.h>
#define N 1048576
typedef struct { double re, im; } Complex;
static Complex data[N], turns[N / 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static Complex mul(Complex a, Complex b) { return (Complex){a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re}; }
static Complex add(Complex a, Complex b) { return (Complex){a.re + b.re, a.im + b.im}; }
static Complex sub(Complex a, Complex b) { return (Complex){a.re - b.re, a.im - b.im}; }

/* The roots of one, from products of the ones at each power of two, which halve the angle of the one before. */
static void find_turns(void) {
  Complex root = {0, 1}; turns[0] = (Complex){1, 0}; static Complex roots[N / 2];
  for (long m = N / 4; m > 0; m /= 2) { roots[m] = root; double re = sqrt((1 + root.re) / 2); root = (Complex){re, root.im / (2 * re)}; }
  for (long m = 1; m < N / 2; m *= 2) for (long k = 0; k < m; k++) turns[m + k] = mul(turns[k], roots[m]);
}
static void transform(double sign) {
  for (long i = 1, j = 0; i < N; i++) {
    long bit = N >> 1; while (j & bit) { j ^= bit; bit >>= 1; } j |= bit;
    if (i < j) { Complex t = data[i]; data[i] = data[j]; data[j] = t; }
  }
  for (long half = 1; half < N; half *= 2) {
    long step = N / 2 / half;
    for (long at = 0; at < N; at += 2 * half) for (long k = 0; k < half; k++) {
      Complex w = turns[k * step]; w.im *= sign;
      Complex a = data[at + k], b = mul(data[at + k + half], w);
      data[at + k] = add(a, b); data[at + k + half] = sub(a, b);
    }
  }
}
int main(void) {
  find_turns();
  for (long i = 0; i < N; i++) { data[i].re = next() % 256; data[i].im = next() % 256; }
  transform(1);
  long top = 1; double most = 0;
  for (long i = 1; i < N; i++) { double e = data[i].re * data[i].re + data[i].im * data[i].im; if (e > most) { most = e; top = i; } }
  transform(-1);
  long right = 0; seed = 12345;
  for (long i = 0; i < N; i++) { long re = (long)(data[i].re / N + 0.5), im = (long)(data[i].im / N + 0.5); right += re == next() % 256; right += im == next() % 256; }
  printf("%ld %ld\n", top, right); return 0;
}
