package main

import (
	"fmt"
	"math"
)

const BALLS = 20000
const RAYS = 250000

type V struct{ x, y, z float32 }
type Ball struct {
	center V
	radius float32
}
type Node struct {
	low, high          V
	left, first, count int32
}

var balls [BALLS]Ball
var nodes [BALLS * 2]Node
var made int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func number(limit uint32) float32 { return float32(int32(next()%(limit*16))) * 0.0625 }
func least(a, b float32) float32 { if a < b { return a }; return b }
func most(a, b float32) float32 { if a > b { return a }; return b }
func sqrt(a float32) float32 { return float32(math.Sqrt(float64(a))) }
func along(v V, axis int) float32 { if axis == 0 { return v.x }; if axis == 1 { return v.y }; return v.z }
func build(at, first, count int32) {
	low, high := V{1e9, 1e9, 1e9}, V{-1e9, -1e9, -1e9}
	for i := first; i < first+count; i++ {
		b := &balls[i]
		low.x = least(low.x, b.center.x-b.radius); high.x = most(high.x, b.center.x+b.radius)
		low.y = least(low.y, b.center.y-b.radius); high.y = most(high.y, b.center.y+b.radius)
		low.z = least(low.z, b.center.z-b.radius); high.z = most(high.z, b.center.z+b.radius)
	}
	nodes[at] = Node{low, high, 0, first, count}
	if count <= 4 { return }
	x, y, z := high.x-low.x, high.y-low.y, high.z-low.z
	axis := 2
	if x > y { if x > z { axis = 0 } } else if y > z { axis = 1 }
	middle, from, to := first+count/2, first, first+count-1
	for from < to {
		pivot, i, k := along(balls[(from+to)/2].center, axis), from, to
		for i <= k {
			for along(balls[i].center, axis) < pivot { i++ }
			for along(balls[k].center, axis) > pivot { k-- }
			if i <= k { balls[i], balls[k] = balls[k], balls[i]; i++; k-- }
		}
		if middle <= k { to = k } else if middle >= i { from = i } else { break }
	}
	left := made
	made += 2
	nodes[at].left = left
	build(left, first, middle-first)
	build(left+1, middle, first+count-middle)
}
func enter(n *Node, from, inverse V, limit float32) float32 {
	x0, x1 := (n.low.x-from.x)*inverse.x, (n.high.x-from.x)*inverse.x
	y0, y1 := (n.low.y-from.y)*inverse.y, (n.high.y-from.y)*inverse.y
	z0, z1 := (n.low.z-from.z)*inverse.z, (n.high.z-from.z)*inverse.z
	near := most(most(least(x0, x1), least(y0, y1)), most(least(z0, z1), 0))
	far := least(least(most(x0, x1), most(y0, y1)), least(most(z0, z1), limit))
	if near <= far { return near }
	return 1e30
}
func trace(from, way V) float32 {
	inverse := V{1 / way.x, 1 / way.y, 1 / way.z}
	var stack [64]int32
	top, found, at := 0, float32(1e30), int32(0)
	if enter(&nodes[0], from, inverse, found) == 1e30 { return found }
	for {
		n := &nodes[at]
		if n.left == 0 {
			for i := n.first; i < n.first+n.count; i++ {
				s := &balls[i]
				d := V{s.center.x - from.x, s.center.y - from.y, s.center.z - from.z}
				b := d.x*way.x + d.y*way.y + d.z*way.z
				r := b*b - (d.x*d.x + d.y*d.y + d.z*d.z) + s.radius*s.radius
				if r < 0 { continue }
				t := b - sqrt(r)
				if t > 0 && t < found { found = t }
			}
		} else {
			a, b := n.left, n.left+1
			da, db := enter(&nodes[a], from, inverse, found), enter(&nodes[b], from, inverse, found)
			if db < da { a, b = b, a; da, db = db, da }
			if da != 1e30 { if db != 1e30 { stack[top] = b; top++ }; at = a; continue }
		}
		if top == 0 { return found }
		top--
		at = stack[top]
	}
}
func main() {
	for i := range balls { x, y, z := number(1000), number(1000), number(1000); balls[i] = Ball{V{x, y, z}, number(8) + 1} }
	made = 1
	build(0, 0, BALLS)
	hits, total := int64(0), 0.0
	for i := 0; i < RAYS; i++ {
		x, y, dx, dy, dz := number(1000), number(1000), number(200)-100, number(200)-100, float32(200)
		size := 1 / sqrt(dx*dx+dy*dy+dz*dz)
		t := trace(V{x, y, -10}, V{dx*size + 1e-6, dy*size + 1e-6, dz * size})
		if t != 1e30 { hits++; total += float64(t) }
	}
	fmt.Println(made, hits/1000, int64(total/1000000))
}
