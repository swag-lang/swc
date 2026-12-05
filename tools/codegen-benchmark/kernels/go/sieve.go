package main
import "fmt"
const N=100000000
var f [N+1]byte
func main(){ count:=0
  for i:=2;i<=N;i++ { if f[i]==0 { count++; for j:=i*i;j<=N;j+=i { f[j]=1 } } }
  fmt.Println(count) }
