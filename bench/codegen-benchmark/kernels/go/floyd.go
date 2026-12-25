package main

import "fmt"

const N = 900

var dist [N][N]int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func main() {
	for i := range dist {
		for j := range dist[i] {
			if i == j { dist[i][j] = 0 } else if next()%16 == 0 { dist[i][j] = int32(1 + next()%1000) } else { dist[i][j] = 1000000 }
		}
	}
	for k := range dist {
		for i := range dist {
			d := dist[i][k]
			if d == 1000000 { continue }
			for j := 0; j < N; j++ { if d+dist[k][j] < dist[i][j] { dist[i][j] = d + dist[k][j] } }
		}
	}
	sum, most := int64(0), int32(0)
	for i := range dist { for j := range dist[i] { sum += int64(dist[i][j]); if dist[i][j] > most { most = dist[i][j] } } }
	fmt.Println(sum, most)
}
