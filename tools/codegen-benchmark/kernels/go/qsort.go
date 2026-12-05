package main
import "fmt"
const N=10000000
var a [N]uint32
func qs(lo,hi int){ for lo<hi { p:=a[(lo+hi)>>1]; i,j:=lo,hi
  for i<=j { for a[i]<p { i++ }; for a[j]>p { j-- }; if i<=j { a[i],a[j]=a[j],a[i]; i++; j-- } }
  if j-lo<hi-i { qs(lo,j); lo=i } else { qs(i,hi); hi=j } } }
func main(){ var s uint32=12345; for i:=0;i<N;i++ { s=s*1664525+1013904223; a[i]=s }
  qs(0,N-1); var c uint64; ok:=1; for i:=0;i<N;i++ { c+=uint64(a[i])*uint64(i+1); if i>0 && a[i-1]>a[i] { ok=0 } }; fmt.Println(c,ok) }
