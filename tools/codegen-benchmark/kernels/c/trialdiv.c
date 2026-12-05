#include <stdio.h>
#include <stdint.h>
int main(void){ uint64_t count=0; for(uint64_t n=2;n<1500000;n++){ int prime=1; for(uint64_t d=2;d*d<=n;d++){ if(n%d==0){prime=0;break;} } count+=prime; } printf("%llu\n",(unsigned long long)count); return 0; }
