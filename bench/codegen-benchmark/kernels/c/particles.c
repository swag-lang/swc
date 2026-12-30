#include <stdio.h>
typedef struct {float x,y,z;} V;
static V add(V a,V b){ V r={a.x+b.x,a.y+b.y,a.z+b.z}; return r; }
static V mul(V a,float s){ V r={a.x*s,a.y*s,a.z*s}; return r; }
#define N 1000
static V pos[N],vel[N];
int main(void){ for(int i=0;i<N;i++){ pos[i].x=(float)(i%10); pos[i].y=(float)(i%7); pos[i].z=(float)(i%3); vel[i].x=vel[i].y=vel[i].z=0; }
  for(int s=0;s<20000;s++) for(int i=0;i<N;i++){ V acc=mul(pos[i],-0.01f); vel[i]=add(vel[i],mul(acc,0.01f)); pos[i]=add(pos[i],mul(vel[i],0.01f)); }
  double t=0; for(int i=0;i<N;i++) t+=pos[i].x+pos[i].y+pos[i].z; printf("%.0f\n", 10.0 * t); return 0; }
