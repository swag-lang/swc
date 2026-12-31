package main
import "fmt"
const N=16384
var re0,im0,re,im [N]float32
func main(){ for i:=0;i<N;i++ { re0[i]=float32(i%4); im0[i]=float32((i+1)%3) }
  s:=0.0
  for r:=0;r<3000;r++ {
    for i:=0;i<N;i++ { re[i]+=re0[i]; im[i]+=im0[i] }
    for p:=0;p<8;p++ { for i:=0;i<N;i++ { a:=re[i]; b:=im[i]; re[i]=a*0.5-b*0.25; im[i]=a*0.25+b*0.5 } }
    s+=float64(re[7])+float64(im[N-1]) }
  for i:=0;i<N;i++ { s+=float64(re[i])+float64(im[i]) }
  fmt.Printf("%.8f\n",s) }
