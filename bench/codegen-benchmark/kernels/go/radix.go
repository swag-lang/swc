package main

import "fmt"

const N = 4000000

type Item struct{ key, value uint32 }

var items, spare [N]Item
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func sort(from, to []Item) {
	var counts [4][256]uint32
	for i := range from { for p := 0; p < 4; p++ { counts[p][(from[i].key>>(p*8))&255]++ } }
	for p := 0; p < 4; p++ {
		sum := uint32(0)
		for d := range counts[p] { c := counts[p][d]; counts[p][d] = sum; sum += c }
		for i := range from { d := (from[i].key >> (p * 8)) & 255; to[counts[p][d]] = from[i]; counts[p][d]++ }
		from, to = to, from
	}
}
func main() {
	sum := uint64(0)
	for round := 0; round < 5; round++ {
		for i := range items { high := next(); items[i] = Item{high<<12 ^ next(), uint32(i)} }
		sort(items[:], spare[:])
		for i := range items { sum = sum*31 + uint64(items[i].key^items[i].value) }
	}
	fmt.Println(sum)
}
