package main

import "fmt"

const N = 200000
const Rounds = 6

type P struct{ x, y float64 }

var points [N]P
var hull [N + 1]P
var seed uint32 = 12345

func next() uint32 {
	seed = seed*1664525 + 1013904223
	return seed >> 8
}

func coordinate() float64 { return float64(int32(next()%200001)) - 100000 }
func before(a, b P) bool  { return a.x < b.x || (a.x == b.x && a.y < b.y) }
func turn(o, a, b P) float64 {
	return (a.x-o.x)*(b.y-o.y) - (a.y-o.y)*(b.x-o.x)
}

func sift(from, size int32) {
	held := points[from]
	for {
		kid := from*2 + 1
		if kid >= size {
			break
		}
		if kid+1 < size && before(points[kid], points[kid+1]) {
			kid++
		}
		if !before(held, points[kid]) {
			break
		}
		points[from] = points[kid]
		from = kid
	}
	points[from] = held
}

func main() {
	area, corners := 0.0, int64(0)
	for round := 0; round < Rounds; round++ {
		for i := range points {
			for {
				x := coordinate()
				y := coordinate()
				if x*x+y*y <= 1e10 {
					points[i] = P{x, y}
					break
				}
			}
		}
		for i := int32(N/2 - 1); i >= 0; i-- {
			sift(i, N)
		}
		for i := int32(N - 1); i > 0; i-- {
			points[0], points[i] = points[i], points[0]
			sift(0, i)
		}
		size := 0
		for i := 0; i < N; i++ {
			for size >= 2 && turn(hull[size-2], hull[size-1], points[i]) <= 0 {
				size--
			}
			hull[size] = points[i]
			size++
		}
		low := size + 1
		for i := N - 2; i >= 0; i-- {
			for size >= low && turn(hull[size-2], hull[size-1], points[i]) <= 0 {
				size--
			}
			hull[size] = points[i]
			size++
		}
		for k := 0; k+1 < size; k++ {
			area += hull[k].x*hull[k+1].y - hull[k+1].x*hull[k].y
		}
		corners += int64(size - 1)
	}
	fmt.Printf("%d %.0f\n", corners, area/2e6)
}
