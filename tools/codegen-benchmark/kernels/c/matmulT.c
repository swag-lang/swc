#include <stdio.h>
#define N 1024
static float a[N*N],bt[N*N],c[N*N];
int main(void){ for(int i=0;i<N*N;i++){ a[i]=(float)(i%7)*0.5f; bt[i]=(float)(i%5)*0.25f; }
  for(int i=0;i<N;i++) for(int j=0;j<N;j++){ float s=0; for(int k=0;k<N;k++) s+=a[i*N+k]*bt[j*N+k]; c[i*N+j]=s; }
  double t=0; for(int i=0;i<N*N;i++) t+=c[i]; printf("%.1f\n",t); return 0; }
