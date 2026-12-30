package main
import ("fmt";"math")
type B struct{x,y,z,vx,vy,vz,m float64}
var b [5]B
func adv(dt float64){
  for i:=0;i<5;i++ { for j:=i+1;j<5;j++ {
    dx:=b[i].x-b[j].x; dy:=b[i].y-b[j].y; dz:=b[i].z-b[j].z
    d2:=dx*dx+dy*dy+dz*dz; mag:=dt/(d2*math.Sqrt(d2))
    b[i].vx-=dx*b[j].m*mag; b[i].vy-=dy*b[j].m*mag; b[i].vz-=dz*b[j].m*mag
    b[j].vx+=dx*b[i].m*mag; b[j].vy+=dy*b[i].m*mag; b[j].vz+=dz*b[i].m*mag } }
  for i:=0;i<5;i++ { b[i].x+=dt*b[i].vx; b[i].y+=dt*b[i].vy; b[i].z+=dt*b[i].vz } }
func main(){
  for i:=0;i<5;i++ { f:=float64(i); b[i]=B{f*1.1+0.3,f*0.7-1.0,f*0.4+0.2,0.01*f,0.02*f,-0.01*f,1.0+0.1*f} }
  for s:=0;s<10000000;s++ { adv(0.001) }
  e:=0.0; for i:=0;i<5;i++ { e+=0.5*b[i].m*(b[i].vx*b[i].vx+b[i].vy*b[i].vy+b[i].vz*b[i].vz)+b[i].x+b[i].y+b[i].z }
  fmt.Printf("%.0f\n", 100.0 * e) }
