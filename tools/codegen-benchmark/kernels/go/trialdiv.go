package main
import "fmt"
func main(){ var count uint64; for n:=uint64(2);n<1500000;n++ { prime:=true; for d:=uint64(2);d*d<=n;d++ { if n%d==0 { prime=false; break } }; if prime { count++ } }; fmt.Println(count) }
