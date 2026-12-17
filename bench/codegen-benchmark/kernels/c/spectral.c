#include <stdio.h>
#include <math.h>
#define N 3000
static double u[N],v[N],t[N];
static double A(int i,int j){ return 1.0/(double)(((i+j)*(i+j+1)>>1)+i+1); }
static void mulAv(double*x,double*y){ for(int i=0;i<N;i++){ double s=0; for(int j=0;j<N;j++) s+=A(i,j)*x[j]; y[i]=s; } }
static void mulAtv(double*x,double*y){ for(int i=0;i<N;i++){ double s=0; for(int j=0;j<N;j++) s+=A(j,i)*x[j]; y[i]=s; } }
static void mulAtAv(double*x,double*y){ mulAv(x,t); mulAtv(t,y); }
int main(void){ for(int i=0;i<N;i++) u[i]=1; for(int i=0;i<10;i++){ mulAtAv(u,v); mulAtAv(v,u); }
  double vbv=0,vv=0; for(int i=0;i<N;i++){ vbv+=u[i]*v[i]; vv+=v[i]*v[i]; } printf("%.9f\n",sqrt(vbv/vv)); return 0; }
