#include <stdio.h>
#define N 100000000
static unsigned char f[N+1];
int main(void){
  long count=0;
  for(long i=2;i<=N;i++){ if(!f[i]){ count++; for(long j=i*i;j<=N;j+=i) f[j]=1; } }
  printf("%ld\n",count); return 0; }
