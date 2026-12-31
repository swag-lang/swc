#include <stdio.h>
#include <stdint.h>
#define N 16384
static uint8_t a[N],b[N],c[N];
int main(void){ for(uint64_t i=0;i<N;i++){ a[i]=(uint8_t)(i*2654435761ull%251); b[i]=(uint8_t)(i*40503%241); }
  uint64_t s=0;
  for(int r=0;r<40000;r++){
    uint8_t k=(uint8_t)r;
    for(int i=0;i<N;i++) c[i]=(uint8_t)((((uint8_t)(c[i]+a[i])^k)+b[i])-0x21);
    s+=(uint64_t)c[7]+c[N-1]; a[0]=c[1]; }
  for(int i=0;i<N;i++) s+=c[i];
  printf("%llu\n",(unsigned long long)s); return 0; }
