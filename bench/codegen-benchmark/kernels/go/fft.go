package main

import (
	"fmt"
	"math"
)

const N = 1048576

type Complex struct{ re, im float64 }

var data [N]Complex
var turns, roots [N / 2]Complex
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func mul(a, b Complex) Complex { return Complex{a.re*b.re - a.im*b.im, a.re*b.im + a.im*b.re} }
func add(a, b Complex) Complex { return Complex{a.re + b.re, a.im + b.im} }
func sub(a, b Complex) Complex { return Complex{a.re - b.re, a.im - b.im} }
func findTurns() {
	root := Complex{0, 1}
	turns[0] = Complex{1, 0}
	for m := N / 4; m > 0; m /= 2 { roots[m] = root; re := math.Sqrt((1 + root.re) / 2); root = Complex{re, root.im / (2 * re)} }
	for m := 1; m < N/2; m *= 2 { for k := 0; k < m; k++ { turns[m+k] = mul(turns[k], roots[m]) } }
}
func transform(sign float64) {
	for i, j := 1, 0; i < N; i++ {
		bit := N >> 1
		for j&bit != 0 { j ^= bit; bit >>= 1 }
		j |= bit
		if i < j { data[i], data[j] = data[j], data[i] }
	}
	for half := 1; half < N; half *= 2 {
		step := N / 2 / half
		for at := 0; at < N; at += 2 * half {
			for k := 0; k < half; k++ {
				w := turns[k*step]
				w.im *= sign
				a, b := data[at+k], mul(data[at+k+half], w)
				data[at+k] = add(a, b)
				data[at+k+half] = sub(a, b)
			}
		}
	}
}
func main() {
	findTurns()
	for i := range data { data[i].re = float64(next() % 256); data[i].im = float64(next() % 256) }
	transform(1)
	top, most := 1, 0.0
	for i := 1; i < N; i++ { e := data[i].re*data[i].re + data[i].im*data[i].im; if e > most { most = e; top = i } }
	transform(-1)
	right := 0
	seed = 12345
	for i := range data {
		if int64(data[i].re/N+0.5) == int64(next()%256) { right++ }
		if int64(data[i].im/N+0.5) == int64(next()%256) { right++ }
	}
	fmt.Println(top, right)
}
