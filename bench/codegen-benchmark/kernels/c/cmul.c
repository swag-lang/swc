#include <stdio.h>
#define N 16384
static float re0[N],im0[N],re[N],im[N];
int main(void){ for(int i=0;i<N;i++){ re0[i]=(float)(i%4); im0[i]=(float)((i+1)%3); }
  double s=0;
  for(int r=0;r<3000;r++){
    for(int i=0;i<N;i++){ re[i]+=re0[i]; im[i]+=im0[i]; }
    for(int p=0;p<8;p++) for(int i=0;i<N;i++){ float a=re[i],b=im[i]; re[i]=a*0.5f-b*0.25f; im[i]=a*0.25f+b*0.5f; }
    s+=(double)re[7]+(double)im[N-1]; }
  for(int i=0;i<N;i++) s+=(double)re[i]+(double)im[i];
  printf("%.8f\n",s); return 0; }
