#include <stdio.h>
#define N 1024
static float a[N*N],b[N*N],c[N*N];
static void axpy(float*out,const float*row,float s,int n){ for(int j=0;j<n;j++) out[j]+=s*row[j]; }
int main(void){ for(int i=0;i<N*N;i++){ a[i]=(float)(i%7)*0.5f; b[i]=(float)(i%5)*0.25f; }
  for(int i=0;i<N;i++) for(int k=0;k<N;k++) axpy(&c[i*N],&b[k*N],a[i*N+k],N);
  double t=0; for(int i=0;i<N*N;i++) t+=c[i]; printf("%.1f\n",t); return 0; }
