package main

import (
	"fmt"
	"math"
)

const N = 6000000
const Bands = 4

type Band struct{ b0, b1, b2, a1, a2 float32 }
type State struct{ x, y float32 }

var in, out [N * 2]int16
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func bandOf(at, width, gain float32) Band {
	w := 6.2831853 * at / 48000
	s := float32(math.Sin(float64(w))) / (2 * width)
	a := float32(math.Pow(10, float64(gain/40)))
	c := float32(math.Cos(float64(w)))
	d := 1 + s/a
	return Band{(1 + s*a) / d, -2 * c / d, (1 - s*a) / d, -2 * c / d, (1 - s/a) / d}
}
func limit(v float32) float32 {
	if v < -1 { return -1 }
	if v > 1 { return 1 }
	return v
}
func main() {
	level := 0
	for i := range in { level += int(next()%4001) - 2000 - level/16; in[i] = int16(level) }
	bands := [Bands]Band{bandOf(90, 0.8, 5), bandOf(700, 1.2, -4), bandOf(2500, 0.9, 3), bandOf(9000, 0.7, 6)}
	var states [2][Bands]State
	for i := 0; i < N; i++ {
		for c := 0; c < 2; c++ {
			v := float32(in[i*2+c]) / 32768
			for k := range bands {
				b, s := &bands[k], &states[c][k]
				y := b.b0*v + s.x
				s.x = b.b1*v - b.a1*y + s.y
				s.y = b.b2*v - b.a2*y
				v = y
			}
			v = limit(v * 1.5)
			out[i*2+c] = int16((v - v*v*v/3) * 32767)
		}
	}
	loud, energy := 0, 0.0
	for _, o := range out {
		v := float64(o) / 32768
		energy += v * v
		if o > 12000 || o < -12000 { loud++ }
	}
	fmt.Printf("%d %.0f\n", loud/1000, energy/1000)
}
