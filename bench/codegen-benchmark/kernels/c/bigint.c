#include <stdio.h>
#include <stdint.h>
#define MOST 16384
static uint32_t limbs[MOST];
static long count = 1;
static void multiply(uint32_t by) {
  uint64_t carry = 0;
  for (long i = 0; i < count; i++) { carry += (uint64_t)limbs[i] * by; limbs[i] = (uint32_t)carry; carry >>= 32; }
  if (carry) limbs[count++] = (uint32_t)carry;
}
static uint32_t divide(uint32_t by) {
  uint64_t rest = 0;
  for (long i = count - 1; i >= 0; i--) { rest = rest << 32 | limbs[i]; limbs[i] = (uint32_t)(rest / by); rest %= by; }
  while (count > 0 && !limbs[count - 1]) count--;
  return (uint32_t)rest;
}
int main(void) {
  limbs[0] = 1;
  for (uint32_t i = 2; i <= 20000; i++) multiply(i);
  long digits = 0, sum = 0;
  while (count > 0) { uint32_t part = divide(1000000000); for (int k = 0; k < 9 && (count > 0 || part); k++) { sum += part % 10; part /= 10; digits++; } }
  printf("%ld %ld\n", digits, sum); return 0;
}
