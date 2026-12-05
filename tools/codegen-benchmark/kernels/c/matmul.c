#include <stdio.h>
#define N 1024
static float a[N*N], b[N*N], c[N*N];
int main(void){
  for(int i=0;i<N*N;i++){ a[i]=(float)(i%7)*0.5f; b[i]=(float)(i%5)*0.25f; c[i]=0; }
  for(int i=0;i<N;i++) for(int k=0;k<N;k++){ float s=a[i*N+k]; for(int j=0;j<N;j++) c[i*N+j]+=s*b[k*N+j]; }
  double t=0; for(int i=0;i<N*N;i++) t+=c[i]; printf("%.1f\n",t); return 0; }
