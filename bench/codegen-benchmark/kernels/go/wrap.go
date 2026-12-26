package main

import "fmt"

const N = 300000

var sizes [N]int32
var ends, cost, breaks [N + 1]int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func main() {
	for i := range sizes { sizes[i] = 1 + int32(next()%6+next()%5); if i%97 == 96 { sizes[i] = -sizes[i] } }
	sum, lines := uint64(0), 0
	for width := int32(60); width < 140; width += 4 {
		for first := 0; first < N; {
			last := first
			for last < N && sizes[last] > 0 { last++ }
			if last < N { last++ }
			count := last - first
			cost[0], ends[0] = 0, 0
			for i := 1; i <= count; i++ {
				size := sizes[first+i-1]
				if size < 0 { size = -size }
				ends[i] = ends[i-1] + size + 1
				best, from := int32(0x7FFFFFFF), int32(0)
				for j := i - 1; j >= 0; j-- {
					empty := width - (ends[i] - ends[j] - 1)
					if empty < 0 { break }
					total := cost[j]
					if i != count { total += empty * empty }
					if total < best { best = total; from = int32(j) }
				}
				cost[i], breaks[i] = best, from
			}
			for i := count; i > 0; i = int(breaks[i]) { lines++ }
			sum = sum*31 + uint64(cost[count])
			first = last
		}
	}
	fmt.Println(lines, sum)
}
