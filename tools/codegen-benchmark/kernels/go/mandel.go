package main
import "fmt"
func main(){ const W,H,MAX=2400,2400,200; inside:=0
  for py:=0;py<H;py++ { for px:=0;px<W;px++ {
    cr:=-2.0+3.0*float64(px)/W; ci:=-1.5+3.0*float64(py)/H; zr,zi:=0.0,0.0; k:=0
    for k<MAX && zr*zr+zi*zi<=4.0 { t:=zr*zr-zi*zi+cr; zi=2*zr*zi+ci; zr=t; k++ }
    if k==MAX { inside++ } } }
  fmt.Println(inside) }
