#include <stdio.h>
#include <stdint.h>
#define N 200000000
static uint8_t b[N];
int main(void){ uint32_t s=1; for(long i=0;i<N;i++){ s=s*1664525u+1013904223u; b[i]=(uint8_t)(s>>24); }
  uint64_t h=1469598103934665603ull; for(int p=0;p<3;p++) for(long i=0;i<N;i++){ h^=b[i]; h*=1099511628211ull; }
  printf("%llu\n",(unsigned long long)h); return 0; }
