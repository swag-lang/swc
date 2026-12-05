#include <stdio.h>
#define N 1000000
static float x[N],y[N];
int main(void){ for(int i=0;i<N;i++){ x[i]=(float)(i%4); y[i]=0; }
  for(int p=0;p<2000;p++) for(int i=0;i<N;i++) y[i]=y[i]+0.5f*x[i];
  double s=0; for(int i=0;i<N;i++) s+=y[i]; printf("%.1f\n",s); return 0; }
