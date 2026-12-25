package main

import "fmt"

const ITEMS = 1500
const ROOM = 100000

var best [ROOM + 1]int32
var weight, value [ITEMS]int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func main() {
	for i := range weight { weight[i] = int32(next()%400) + 20; value[i] = weight[i]*3 + int32(next()%200) }
	for i := range weight {
		for room := int32(ROOM); room >= weight[i]; room-- {
			with := best[room-weight[i]] + value[i]
			if with > best[room] { best[room] = with }
		}
	}
	sum := uint64(0)
	for i := range best { sum = sum*31 + uint64(best[i]) }
	fmt.Println(best[ROOM], sum)
}
