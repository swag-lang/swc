package main

import (
	"fmt"
	"math"
)

const N, Bones = 40000, 64

type Matrix [3][4]float32
type Vec struct{ x, y, z float32 }
type Vertex struct { at, normal Vec; weights [4]float32; bones [4]uint8 }

var vertices [N]Vertex
var bones [Bones]Matrix
var places, normals [N]Vec
var seed uint32 = 12345

func next() uint32  { seed = seed*1664525 + 1013904223; return seed >> 8 }
func unit() float32 { return float32(next()&0xFFFF) / 65536 }
func main() {
	for i := range vertices {
		v := &vertices[i]
		v.at.x = unit()*2 - 1; v.at.y = unit()*2 - 1; v.at.z = unit()*2 - 1
		v.normal.x = unit(); v.normal.y = unit(); v.normal.z = 1
		rest := float32(1)
		for k := 0; k < 4; k++ {
			v.bones[k] = uint8(next() % Bones)
			if k == 3 { v.weights[k] = rest } else { v.weights[k] = rest * unit() }
			rest -= v.weights[k]
		}
	}
	sum := 0.0
	for frame := 0; frame < 150; frame++ {
		for b := range bones {
			angle := float32((frame*7+b*13)%100) * 0.01
			c, s := 1-angle*angle*0.5, angle-angle*angle*angle/6
			bones[b] = Matrix{{c, -s, 0, angle}, {s, c, 0, angle * 0.5}, {0, 0, 1, -angle}}
		}
		for i := range vertices {
			v := &vertices[i]
			var m Matrix
			b0, b1, b2, b3 := &bones[v.bones[0]], &bones[v.bones[1]], &bones[v.bones[2]], &bones[v.bones[3]]
			for r := 0; r < 3; r++ {
				for c := 0; c < 4; c++ {
					m[r][c] = b0[r][c]*v.weights[0] + b1[r][c]*v.weights[1] + b2[r][c]*v.weights[2] + b3[r][c]*v.weights[3]
				}
			}
			p, n := v.at, v.normal
			places[i] = Vec{m[0][0]*p.x + m[0][1]*p.y + m[0][2]*p.z + m[0][3], m[1][0]*p.x + m[1][1]*p.y + m[1][2]*p.z + m[1][3], m[2][0]*p.x + m[2][1]*p.y + m[2][2]*p.z + m[2][3]}
			x := m[0][0]*n.x + m[0][1]*n.y + m[0][2]*n.z
			y := m[1][0]*n.x + m[1][1]*n.y + m[1][2]*n.z
			z := m[2][0]*n.x + m[2][1]*n.y + m[2][2]*n.z
			scale := 1 / float32(math.Sqrt(float64(x*x+y*y+z*z)))
			normals[i] = Vec{x * scale, y * scale, z * scale}
		}
		for i := 0; i < N; i += 100 { sum += float64(places[i].x + normals[i].y) }
	}
	fmt.Println(int64(sum*0.1 + 0.5))
}
