package main

import "fmt"

const N = 200000
const D = 8
const K = 16

var points [N][D]float64
var centers, sums [K][D]float64
var counts [K]int64
var group [N]int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func distance(a, b *[D]float64) float64 { s := 0.0; for i := 0; i < D; i++ { d := a[i] - b[i]; s += d * d }; return s }
func main() {
	for i := range points {
		home := int64(next() % 23)
		for d := range points[i] { points[i][d] = float64((home*(int64(d)+3))%29)*8 + float64(next()%1000)*0.03125 }
	}
	for k := range centers { centers[k] = points[k*1000] }
	moved, rounds, total := int64(0), 0, 0.0
	for ; rounds < 30; rounds++ {
		for k := range sums { counts[k] = 0; sums[k] = [D]float64{} }
		changes := int64(0)
		total = 0
		for i := range points {
			best, least := 0, distance(&points[i], &centers[0])
			for k := 1; k < K; k++ { if s := distance(&points[i], &centers[k]); s < least { least = s; best = k } }
			if group[i] != int32(best) { group[i] = int32(best); changes++ }
			counts[best]++
			total += least
			for d := 0; d < D; d++ { sums[best][d] += points[i][d] }
		}
		for k := range centers { if counts[k] != 0 { for d := 0; d < D; d++ { centers[k][d] = sums[k][d] / float64(counts[k]) } } }
		moved += changes
		if changes == 0 { break }
	}
	sum := uint64(0)
	for i := range group { sum = sum*31 + uint64(group[i]) }
	fmt.Println(rounds, moved, int64(total/1000), sum)
}
