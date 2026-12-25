package main

import "fmt"

const N = 1024

var now, before, after [N][N]float32

func main() {
	now[N/2][N/2] = 1000
	now[N/3][N/4] = 500
	before = now
	for step := 0; step < 300; step++ {
		for y := 1; y < N-1; y++ {
			for x := 1; x < N-1; x++ {
				sum := now[y-1][x] + now[y+1][x] + now[y][x-1] + now[y][x+1] - 4*now[y][x]
				after[y][x] = (2*now[y][x] - before[y][x] + 0.25*sum) * 0.999
			}
		}
		before = now
		now = after
	}
	total := 0.0
	for y := range now { for x := range now[y] { total += float64(now[y][x] * now[y][x]) } }
	fmt.Println(int64(total * 100))
}
