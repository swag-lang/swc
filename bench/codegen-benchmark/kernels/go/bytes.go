package main

import "fmt"

const N = 16384

var a, b, c [N]uint8

func main() {
	for i := uint64(0); i < N; i++ {
		a[i] = uint8(i * 2654435761 % 251)
		b[i] = uint8(i * 40503 % 241)
	}
	var s uint64
	for r := 0; r < 40000; r++ {
		k := uint8(r)
		for i := 0; i < N; i++ {
			c[i] = (((c[i] + a[i]) ^ k) + b[i]) - 0x21
		}
		s += uint64(c[7]) + uint64(c[N-1])
		a[0] = c[1]
	}
	for i := 0; i < N; i++ {
		s += uint64(c[i])
	}
	fmt.Println(s)
}
