package main
import "fmt"
const N=1024
var a,b,c [N*N]float32
func main(){
  for i:=0;i<N*N;i++ { a[i]=float32(i%7)*0.5; b[i]=float32(i%5)*0.25 }
  for i:=0;i<N;i++ { for k:=0;k<N;k++ { s:=a[i*N+k]; row:=b[k*N:k*N+N]; out:=c[i*N:i*N+N]; for j:=0;j<N;j++ { out[j]+=s*row[j] } } }
  t:=0.0; for i:=0;i<N*N;i++ { t+=float64(c[i]) }; fmt.Printf("%.1f\n",t) }
