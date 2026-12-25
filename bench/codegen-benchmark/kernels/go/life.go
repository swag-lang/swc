package main

import "fmt"

const W = 1024
const H = 768

type Grid [H + 2][W + 2]byte

var one, two Grid
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func turn(from, to *Grid) {
	for y := 1; y <= H; y++ {
		a, b, c, out := &from[y-1], &from[y], &from[y+1], &to[y]
		for x := 1; x <= W; x++ {
			n := a[x-1] + a[x] + a[x+1] + b[x-1] + b[x+1] + c[x-1] + c[x] + c[x+1]
			if n == 3 || (n == 2 && b[x] != 0) { out[x] = 1 } else { out[x] = 0 }
		}
	}
}
func main() {
	for y := 1; y <= H; y++ { for x := 1; x <= W; x++ { one[y][x] = byte(next() >> 5 & 1) } }
	for i := 0; i < 100; i++ { turn(&one, &two); turn(&two, &one) }
	count, h := 0, uint32(2166136261)
	for y := 1; y <= H; y++ { for x := 1; x <= W; x++ { count += int(one[y][x]); h = (h ^ uint32(one[y][x])) * 16777619 } }
	fmt.Println(count, h)
}
