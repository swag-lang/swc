package main
import "fmt"
func main(){ var best,bestn uint64
  for n:=uint64(1);n<6000000;n++ { x:=n; var s uint64; for x!=1 { if x&1==1 { x=3*x+1 } else { x>>=1 }; s++ }; if s>best { best=s; bestn=n } }
  fmt.Println(bestn,best) }
