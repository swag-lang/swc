package main

import (
	"fmt"
	"math"
)

const W, H = 96, 96

type Vec struct{ x, y, z float32 }
type Knot struct { at, old Vec; weight float32 }
type Link struct { a, b int32; length float32 }

var knots [W * H]Knot
var links [W * H * 4]Link
var count = 0

func join(a, b int, length float32) { links[count] = Link{int32(a), int32(b), length}; count++ }
func sqrt(x float32) float32         { return float32(math.Sqrt(float64(x))) }
func main() {
	for y := 0; y < H; y++ {
		for x := 0; x < W; x++ {
			k := &knots[y*W+x]
			k.at = Vec{float32(x) * 0.1, 0, float32(y) * 0.1}
			k.old, k.weight = k.at, 1
			if y == 0 && x%8 == 0 { k.weight = 0 }
			if x > 0 { join(y*W+x-1, y*W+x, 0.1) }
			if y > 0 { join(y*W-W+x, y*W+x, 0.1) }
			if x > 0 && y > 0 { join(y*W-W+x-1, y*W+x, 0.14142136); join(y*W-W+x, y*W+x-1, 0.14142136) }
		}
	}
	for step := 0; step < 100; step++ {
		for i := range knots {
			k := &knots[i]
			if k.weight == 0 { continue }
			old := k.at
			k.at.x += (k.at.x - k.old.x) * 0.99
			k.at.y += (k.at.y-k.old.y)*0.99 - 0.002
			k.at.z += (k.at.z - k.old.z) * 0.99
			k.old = old
		}
		for turn := 0; turn < 8; turn++ {
			for i := 0; i < count; i++ {
				link := &links[i]
				a, b := &knots[link.a], &knots[link.b]
				dx, dy, dz := b.at.x-a.at.x, b.at.y-a.at.y, b.at.z-a.at.z
				length, weight := sqrt(dx*dx+dy*dy+dz*dz), a.weight+b.weight
				if weight == 0 || length == 0 { continue }
				push := (length - link.length) / (length * weight)
				pa, pb := push*a.weight, push*b.weight
				a.at.x += dx * pa; a.at.y += dy * pa; a.at.z += dz * pa
				b.at.x -= dx * pb; b.at.y -= dy * pb; b.at.z -= dz * pb
			}
		}
		for i := range knots {
			p := &knots[i].at
			dx, dy, dz := p.x-4.8, p.y+3, p.z-4
			far := dx*dx + dy*dy + dz*dz
			if far < 4 && knots[i].weight > 0 {
				scale := 2 / sqrt(far)
				p.x, p.y, p.z = 4.8+dx*scale, -3+dy*scale, 4+dz*scale
			}
		}
	}
	low := 0.0
	for i := range knots { low += float64(knots[i].at.y) }
	fmt.Println(count, int64(-low/(W*H)*10+0.5))
}
