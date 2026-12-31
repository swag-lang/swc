package main

import "fmt"

const N = 16384

var a [N]int32
var b [N]uint32

func main() {
	for i := uint64(0); i < N; i++ {
		a[i] = int32(uint32(i*2654435761%1000003)) - 500000
		b[i] = uint32(i * 40503 % 65521)
	}
	var s uint64
	for r := 0; r < 20000; r++ {
		var sum uint32
		lo, hi := a[0], a[0]
		var top uint32
		k := int32(s & 0xFFFF)
		ku := uint32(s>>16) & 0xFFFF
		for i := 0; i < N; i++ {
			v := a[i] ^ k
			sum += uint32(v)
			if v < lo {
				lo = v
			}
			if v > hi {
				hi = v
			}
			u := b[i] ^ ku
			if u > top {
				top = u
			}
		}
		s += uint64(sum) + uint64(uint32(lo)) + uint64(uint32(hi)) + uint64(top)
		a[r&63] = int32(r)
	}
	fmt.Println(s)
}
