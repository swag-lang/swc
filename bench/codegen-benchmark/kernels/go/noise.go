package main

import (
	"fmt"
	"math"
)

const W = 1024
const H = 1024

var order [512]uint8
var height [W * H]float32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func fade(t float32) float32 { return t * t * t * (t*(t*6-15) + 10) }
func mix(a, b, t float32) float32 { return a + t*(b-a) }
func slope(hash uint8, x, y float32) float32 {
	h := hash & 7
	u, v := x, y
	if h >= 4 { u, v = y, x }
	if h&1 != 0 { u = -u }
	if h&2 != 0 { return u - 2*v }
	return u + 2*v
}
func floor(x float32) float32 { return float32(math.Floor(float64(x))) }
func noise(x, y float32) float32 {
	fx, fy := floor(x), floor(y)
	cx, cy := int32(fx)&255, int32(fy)&255
	dx, dy := x-fx, y-fy
	u, v := fade(dx), fade(dy)
	a, b := int32(order[cx])+cy, int32(order[cx+1])+cy
	return mix(mix(slope(order[a], dx, dy), slope(order[b], dx-1, dy), u),
		mix(slope(order[a+1], dx, dy-1), slope(order[b+1], dx-1, dy-1), u), v)
}
func main() {
	for i := 0; i < 256; i++ { order[i] = uint8(i) }
	for i := 255; i > 0; i-- { k := next() % uint32(i+1); order[i], order[k] = order[k], order[i] }
	for i := 0; i < 256; i++ { order[i+256] = order[i] }
	for y := int32(0); y < H; y++ {
		for x := int32(0); x < W; x++ {
			sum, size, scale := float32(0), float32(1), float32(0.0078125)
			for octave := 0; octave < 6; octave++ {
				sum += noise(float32(x-300)*scale+0.37, float32(y-500)*scale+0.71) * size
				size *= 0.5
				scale *= 2
			}
			height[int64(y)*W+int64(x)] = sum
		}
	}
	total, high := 0.0, int64(0)
	for i := range height { total += float64(height[i] * height[i]); if height[i] > 0 { high++ } }
	fmt.Println(int64(total/1000), high/1000)
}
