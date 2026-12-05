package main
import "fmt"
const N=1024
var a,b,c [N*N]float32
func axpy(out,row []float32,s float32){ for j:=range out { out[j]+=s*row[j] } }
func main(){ for i:=0;i<N*N;i++ { a[i]=float32(i%7)*0.5; b[i]=float32(i%5)*0.25 }
  for i:=0;i<N;i++ { for k:=0;k<N;k++ { axpy(c[i*N:i*N+N],b[k*N:k*N+N],a[i*N+k]) } }
  t:=0.0; for i:=0;i<N*N;i++ { t+=float64(c[i]) }; fmt.Printf("%.1f\n",t) }
