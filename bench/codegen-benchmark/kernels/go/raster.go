package main

import "fmt"

const W = 1024
const H = 768

type Point struct{ x, y, z float32 }
type Triangle struct {
	a, b, c Point
	color   uint32
}

var depth [W * H]float32
var color [W * H]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func number(limit uint32) float32 { return float32(int32(next()%(limit*16))) * 0.0625 }
func edge(a, b Point, x, y float32) float32 { return (b.x-a.x)*(y-a.y) - (b.y-a.y)*(x-a.x) }
func least(a, b float32) float32 { if a < b { return a }; return b }
func most(a, b float32) float32 { if a > b { return a }; return b }
func draw(t *Triangle) int64 {
	a, b, c := t.a, t.b, t.c
	area := edge(a, b, c.x, c.y)
	if area == 0 { return 0 }
	if area < 0 { b, c = c, b; area = -area }
	x0, x1 := int32(most(0, least(a.x, least(b.x, c.x)))), int32(least(W-1, most(a.x, most(b.x, c.x))))
	y0, y1 := int32(most(0, least(a.y, least(b.y, c.y)))), int32(least(H-1, most(a.y, most(b.y, c.y))))
	drawn, scale := int64(0), 1/area
	for y := y0; y <= y1; y++ {
		for x := x0; x <= x1; x++ {
			px, py := float32(x)+0.5, float32(y)+0.5
			u, v, w := edge(b, c, px, py), edge(c, a, px, py), edge(a, b, px, py)
			if u < 0 || v < 0 || w < 0 { continue }
			z := (u*a.z + v*b.z + w*c.z) * scale
			at := int64(y)*W + int64(x)
			if z < depth[at] {
				depth[at] = z
				color[at] = t.color + uint32(int32(u*scale*63))
				drawn++
			}
		}
	}
	return drawn
}
func main() {
	drawn, sum := int64(0), uint64(0)
	for frame := 0; frame < 6; frame++ {
		for i := range depth { depth[i] = 1e9; color[i] = 0 }
		for i := 0; i < 6000; i++ {
			size := 10 + next()%90
			x, y, z := number(W), number(H), number(100)
			bx, by, bz := number(size), number(size), number(10)
			cx, cy, cz := number(size), number(size), number(10)
			t := Triangle{Point{x, y, z}, Point{x + bx, y + by, z + bz}, Point{x - cx, y + cy, z + cz}, next() & 0xC0C0C0}
			drawn += draw(&t)
		}
		for i := range color { sum = sum*31 + uint64(color[i]) }
	}
	fmt.Println(drawn, sum)
}
