package main
import "fmt"
const N=16384
var a,b,c [N]uint32
func main(){ for i:=0;i<N;i++ { a[i]=uint32(uint64(i)*2654435761%1000003); b[i]=uint32(uint64(i)*40503%65521) }
  var s uint64
  for r:=0;r<20000;r++ {
    for i:=0;i<N;i++ { x:=a[i]+(c[i]&0xFFFFF); c[i]=((x*3+b[i])^(x>>3))-b[i] }
    s+=uint64(c[7])+uint64(c[N-1]); a[0]=c[1] }
  for i:=0;i<N;i++ { s+=uint64(c[i]) }
  fmt.Println(s) }
