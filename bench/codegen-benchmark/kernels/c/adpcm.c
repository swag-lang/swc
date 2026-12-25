#include <stdint.h>
#include <stdio.h>
#define N 12000000
static const int32_t Steps[89] = {7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767};
static const int32_t Moves[8] = {-1, -1, -1, -1, 2, 4, 6, 8};
static int16_t sound[N], back[N];
static uint8_t code[N / 2];
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
typedef struct { int32_t value, index; } State;
static int32_t clamp(int32_t x, int32_t low, int32_t high) { return x < low ? low : x > high ? high : x; }
static void move(State *s, int32_t c) {
  int32_t step = Steps[s->index], diff = step >> 3;
  if (c & 4) diff += step;
  if (c & 2) diff += step >> 1;
  if (c & 1) diff += step >> 2;
  s->value = clamp(c & 8 ? s->value - diff : s->value + diff, -32768, 32767);
  s->index = clamp(s->index + Moves[c & 7], 0, 88);
}
static int32_t encode(State *s, int32_t x) {
  int32_t step = Steps[s->index], diff = x - s->value, c = 0;
  if (diff < 0) { c = 8; diff = -diff; }
  if (diff >= step) { c |= 4; diff -= step; }
  if (diff >= step >> 1) { c |= 2; diff -= step >> 1; }
  if (diff >= step >> 2) c |= 1;
  move(s, c);
  return c;
}
int main(void) {
  int32_t level = 0, speed = 0;
  for (int i = 0; i < N; i++) {
    speed += (int32_t)(next() % 401) - 200 - level / 64;
    speed -= speed / 16;
    level = clamp(level + speed, -32768, 32767);
    sound[i] = (int16_t)level;
  }
  State in = {0, 0}, out = {0, 0};
  for (int i = 0; i < N; i += 2) { int32_t low = encode(&in, sound[i]); code[i / 2] = (uint8_t)(low | encode(&in, sound[i + 1]) << 4); }
  for (int i = 0; i < N; i += 2) { move(&out, code[i / 2] & 15); back[i] = (int16_t)out.value; move(&out, code[i / 2] >> 4); back[i + 1] = (int16_t)out.value; }
  int64_t error = 0; uint64_t sum = 0;
  for (int i = 0; i < N; i++) { int32_t d = sound[i] - back[i]; error += d < 0 ? -d : d; }
  for (int i = 0; i < N / 2; i++) sum = sum * 31 + code[i];
  printf("%lld %llu\n", (long long)error, (unsigned long long)sum);
}
