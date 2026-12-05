#include <stdio.h>
int main(void){
  unsigned long best=0,bestn=0;
  for(unsigned long n=1;n<6000000;n++){ unsigned long x=n,s=0; while(x!=1){ x=(x&1)?3*x+1:x>>1; s++; } if(s>best){best=s;bestn=n;} }
  printf("%lu %lu\n",bestn,best); return 0; }
