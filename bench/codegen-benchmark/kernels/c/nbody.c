#include <stdio.h>
#include <math.h>
typedef struct {double x,y,z,vx,vy,vz,m;} B;
static B b[5];
static void adv(double dt){
  for(int i=0;i<5;i++) for(int j=i+1;j<5;j++){
    double dx=b[i].x-b[j].x, dy=b[i].y-b[j].y, dz=b[i].z-b[j].z;
    double d2=dx*dx+dy*dy+dz*dz; double mag=dt/(d2*sqrt(d2));
    b[i].vx-=dx*b[j].m*mag; b[i].vy-=dy*b[j].m*mag; b[i].vz-=dz*b[j].m*mag;
    b[j].vx+=dx*b[i].m*mag; b[j].vy+=dy*b[i].m*mag; b[j].vz+=dz*b[i].m*mag;}
  for(int i=0;i<5;i++){ b[i].x+=dt*b[i].vx; b[i].y+=dt*b[i].vy; b[i].z+=dt*b[i].vz; }
}
int main(void){
  for(int i=0;i<5;i++){ b[i].x=i*1.1+0.3; b[i].y=i*0.7-1.0; b[i].z=i*0.4+0.2; b[i].vx=0.01*i; b[i].vy=0.02*i; b[i].vz=-0.01*i; b[i].m=1.0+0.1*i; }
  for(long s=0;s<10000000;s++) adv(0.001);
  double e=0; for(int i=0;i<5;i++) e+=0.5*b[i].m*(b[i].vx*b[i].vx+b[i].vy*b[i].vy+b[i].vz*b[i].vz)+b[i].x+b[i].y+b[i].z;
  printf("%.0f\n", 100.0 * e); return 0; }
