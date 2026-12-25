package main

import (
	"fmt"
	"math"
)

const N = 1000

var m [N][N]float64
var b, x [N]float64
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func main() {
	for i := range m { for j := range m[i] { m[i][j] = float64(next())/16777216.0 - 0.5; b[i] += m[i][j] } }
	h := uint64(0)
	for k := 0; k < N; k++ {
		p := k
		for i := k + 1; i < N; i++ { if math.Abs(m[i][k]) > math.Abs(m[p][k]) { p = i } }
		h = h*31 + uint64(p)
		if p != k { for j := k; j < N; j++ { m[k][j], m[p][j] = m[p][j], m[k][j] }; b[k], b[p] = b[p], b[k] }
		for i := k + 1; i < N; i++ { f := m[i][k] / m[k][k]; for j := k; j < N; j++ { m[i][j] -= f * m[k][j] }; b[i] -= f * b[k] }
	}
	for i := N - 1; i >= 0; i-- { s := b[i]; for j := i + 1; j < N; j++ { s -= m[i][j] * x[j] }; x[i] = s / m[i][i] }
	right := 0
	for i := range x { if math.Abs(x[i]-1) < 1e-6 { right++ } }
	fmt.Println(h, right)
}
