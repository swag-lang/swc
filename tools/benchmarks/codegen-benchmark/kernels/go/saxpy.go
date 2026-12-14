package main
import "fmt"
const N=1000000
var x,y [N]float32
func main(){ for i:=0;i<N;i++ { x[i]=float32(i%4) }
  for p:=0;p<2000;p++ { for i:=0;i<N;i++ { y[i]=y[i]+0.5*x[i] } }
  s:=0.0; for i:=0;i<N;i++ { s+=float64(y[i]) }; fmt.Printf("%.1f\n",s) }
