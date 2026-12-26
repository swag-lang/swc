package main

import ("fmt"; "math")

const N = 60000
const PER = 8

var values [N * (PER*2 + 1)]float64
var columns [N * (PER*2 + 1)]int32
var starts [N + 1]int32
var x, r, p, q [N]float64
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func multiply(out, in *[N]float64) {
	for i := range out {
		sum := 0.0
		for k := starts[i]; k < starts[i+1]; k++ { sum += values[k] * in[columns[k]] }
		out[i] = sum
	}
}
func dot(a, b *[N]float64) float64 { sum := 0.0; for i := range a { sum += a[i] * b[i] }; return sum }
func main() {
	var far [PER]int
	count := 0
	for i := range far { far[i] = 1 + i*37 + int(next()%300)*i }
	for i := 0; i < N; i++ {
		starts[i] = int32(count)
		for k := PER - 1; k >= 0; k-- { if i >= far[k] { values[count] = -1.0 / float64(k+1); columns[count] = int32(i - far[k]); count++ } }
		values[count] = 5.6; columns[count] = int32(i); count++
		for k := 0; k < PER; k++ { if i+far[k] < N { values[count] = -1.0 / float64(k+1); columns[count] = int32(i + far[k]); count++ } }
	}
	starts[N] = int32(count)
	total := 0.0
	for round := 0; round < 4; round++ {
		for i := range x { x[i] = 0; r[i] = float64(next()%1000) * 0.001; p[i] = r[i] }
		before := dot(&r, &r)
		for step := 0; step < 50; step++ {
			multiply(&q, &p)
			a := before / dot(&p, &q)
			for i := range x { x[i] += a * p[i]; r[i] -= a * q[i] }
			after := dot(&r, &r); b := after / before
			for i := range p { p[i] = r[i] + b*p[i] }
			before = after
		}
		total += math.Sqrt(dot(&x, &x))
	}
	fmt.Println(count, int64(total*100+0.5))
}
