#include <stdio.h>
int main(void){
  long inside=0; const int W=2400,H=2400,MAX=200;
  for(int py=0;py<H;py++) for(int px=0;px<W;px++){
    double cr=-2.0+3.0*px/W, ci=-1.5+3.0*py/H, zr=0,zi=0; int k=0;
    while(k<MAX && zr*zr+zi*zi<=4.0){ double t=zr*zr-zi*zi+cr; zi=2*zr*zi+ci; zr=t; k++; }
    if(k==MAX) inside++; }
  printf("%ld\n",inside); return 0; }
