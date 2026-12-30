package main
import "fmt"
type V struct{x,y,z float32}
func add(a,b V) V { return V{a.x+b.x,a.y+b.y,a.z+b.z} }
func mul(a V,s float32) V { return V{a.x*s,a.y*s,a.z*s} }
const N=1000
var pos,vel [N]V
func main(){ for i:=0;i<N;i++ { pos[i]=V{float32(i%10),float32(i%7),float32(i%3)} }
  for s:=0;s<20000;s++ { for i:=0;i<N;i++ { acc:=mul(pos[i],-0.01); vel[i]=add(vel[i],mul(acc,0.01)); pos[i]=add(pos[i],mul(vel[i],0.01)) } }
  t:=0.0; for i:=0;i<N;i++ { t+=float64(pos[i].x+pos[i].y+pos[i].z) }; fmt.Printf("%.0f\n", 10.0 * t) }
