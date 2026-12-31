#include <stdio.h>
#include <stdint.h>
#define N 16384
static int32_t a[N]; static uint32_t b[N];
int main(void){ for(uint64_t i=0;i<N;i++){ a[i]=(int32_t)(uint32_t)(i*2654435761ull%1000003)-500000; b[i]=(uint32_t)(i*40503%65521); }
  uint64_t s=0;
  for(int r=0;r<20000;r++){
    uint32_t sum=0; int32_t lo=a[0],hi=a[0]; uint32_t top=0; int32_t k=(int32_t)(s&0xFFFF); uint32_t ku=(uint32_t)(s>>16)&0xFFFF;
    for(int i=0;i<N;i++){ int32_t v=a[i]^k; sum+=(uint32_t)v; if(v<lo)lo=v; if(v>hi)hi=v; uint32_t u=b[i]^ku; if(u>top)top=u; }
    s+=(uint64_t)sum+(uint32_t)lo+(uint32_t)hi+top; a[r&63]=r; }
  printf("%llu\n",(unsigned long long)s); return 0; }
