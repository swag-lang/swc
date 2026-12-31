#include <stdio.h>
static long fib(long n, unsigned long long path){ return n<2?n+(long)((path>>7)&1):fib(n-1,path*31+1)+fib(n-2,path*31+2); }
int main(int argc, char** argv){ (void)argv; printf("%ld\n",fib(41+argc,0)); return 0; }
