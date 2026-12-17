package main
import ("fmt";"math")
const N=3000
var u,v,t [N]float64
func A(i,j int) float64 { return 1.0/float64(((i+j)*(i+j+1)>>1)+i+1) }
func mulAv(x,y *[N]float64){ for i:=0;i<N;i++ { s:=0.0; for j:=0;j<N;j++ { s+=A(i,j)*x[j] }; y[i]=s } }
func mulAtv(x,y *[N]float64){ for i:=0;i<N;i++ { s:=0.0; for j:=0;j<N;j++ { s+=A(j,i)*x[j] }; y[i]=s } }
func main(){ for i:=range u { u[i]=1 }; for k:=0;k<10;k++ { mulAv(&u,&t); mulAtv(&t,&v); mulAv(&v,&t); mulAtv(&t,&u) }
  vbv,vv:=0.0,0.0; for i:=0;i<N;i++ { vbv+=u[i]*v[i]; vv+=v[i]*v[i] }; fmt.Printf("%.9f\n",math.Sqrt(vbv/vv)) }
