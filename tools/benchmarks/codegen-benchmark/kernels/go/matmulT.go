package main
import "fmt"
const N=1024
var a,bt,c [N*N]float32
func main(){ for i:=0;i<N*N;i++ { a[i]=float32(i%7)*0.5; bt[i]=float32(i%5)*0.25 }
  for i:=0;i<N;i++ { for j:=0;j<N;j++ { var s float32; for k:=0;k<N;k++ { s+=a[i*N+k]*bt[j*N+k] }; c[i*N+j]=s } }
  t:=0.0; for i:=0;i<N*N;i++ { t+=float64(c[i]) }; fmt.Printf("%.1f\n",t) }
