#include <stdio.h>
#include <stdint.h>
#define N 16384
static uint32_t a[N],b[N],c[N];
int main(void){ for(uint64_t i=0;i<N;i++){ a[i]=(uint32_t)(i*2654435761ull%1000003); b[i]=(uint32_t)(i*40503%65521); }
  uint64_t s=0;
  for(int r=0;r<20000;r++){
    for(int i=0;i<N;i++) { uint32_t x=a[i]+(c[i]&0xFFFFF); c[i]=((x*3+b[i])^(x>>3))-b[i]; }
    s+=(uint64_t)c[7]+c[N-1]; a[0]=c[1]; }
  for(int i=0;i<N;i++) s+=c[i];
  printf("%llu\n",(unsigned long long)s); return 0; }
