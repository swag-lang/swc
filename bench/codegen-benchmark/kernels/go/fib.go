package main
import (
	"fmt"
	"os"
)
func fib(n int64, path uint64) int64 { if n<2 { return n+int64((path>>7)&1) }; return fib(n-1,path*31+1)+fib(n-2,path*31+2) }
func main(){ fmt.Println(fib(41+int64(len(os.Args)),0)) }
