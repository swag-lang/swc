package main
import "fmt"
const N=200000000
var b [N]uint8
func main(){ var s uint32=1; for i:=0;i<N;i++ { s=s*1664525+1013904223; b[i]=uint8(s>>24) }
  var h uint64=1469598103934665603; for p:=0;p<3;p++ { for i:=0;i<N;i++ { h^=uint64(b[i]); h*=1099511628211 } }; fmt.Println(h) }
