package main

import "fmt"

const N = 14000

var a, b [N]byte
var row [N + 1]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func main() {
	for i := range a { a[i] = byte(next() >> 5 & 3) }
	for i, k := 0, 0; i < N; i++ {
		v := next() >> 5 & 31
		if v < 4 { b[i] = byte(v) } else { b[i] = a[k%N] }
		if v == 4 { k += 2 } else if v != 5 { k++ }
	}
	for j := range row { row[j] = uint32(j) }
	sum := uint64(0)
	for i := 1; i <= N; i++ {
		corner := row[0]
		row[0] = uint32(i)
		for j := 1; j <= N; j++ {
			up, change := row[j], corner
			if a[i-1] != b[j-1] { change++ }
			row[j] = min(change, min(up, row[j-1])+1)
			corner = up
		}
		sum += uint64(row[N])
	}
	fmt.Println(row[N], sum)
}
