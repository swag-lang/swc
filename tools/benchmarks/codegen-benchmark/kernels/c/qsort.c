#include <stdio.h>
#include <stdint.h>
#define N 10000000
static uint32_t a[N];
static void qs(long lo,long hi){ while(lo<hi){ uint32_t p=a[(lo+hi)>>1]; long i=lo,j=hi; while(i<=j){ while(a[i]<p)i++; while(a[j]>p)j--; if(i<=j){ uint32_t t=a[i];a[i]=a[j];a[j]=t;i++;j--; } }
  if(j-lo<hi-i){ qs(lo,j); lo=i; } else { qs(i,hi); hi=j; } } }
int main(void){ uint32_t s=12345; for(long i=0;i<N;i++){ s=s*1664525u+1013904223u; a[i]=s; }
  qs(0,N-1); uint64_t c=0; int ok=1; for(long i=0;i<N;i++){ c+=(uint64_t)a[i]*(uint64_t)(i+1); if(i&&a[i-1]>a[i]) ok=0; } printf("%llu %d\n",(unsigned long long)c,ok); return 0; }
