package main

import (
	"fmt"
	"math/bits"
)

const N = 8000000

var deck [52]byte
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func highest(ranks uint32) uint32 {
	if ranks == 0 { return 0 }
	return uint32(31 - bits.LeadingZeros32(ranks))
}
func straight(ranks uint32) uint32 {
	all := ranks<<1 | ranks>>12
	return highest((all & (all >> 1) & (all >> 2) & (all >> 3) & (all >> 4)) << 4)
}
func top(ranks uint32, count int) uint32 {
	kept := uint32(0)
	for ; count > 0 && ranks != 0; count-- { one := uint32(1) << (highest(ranks) & 31); kept |= one; ranks ^= one }
	return kept
}
func valueOf(cards []byte) uint32 {
	var suits [4]uint32
	var once, twice, thrice, four uint32
	for _, card := range cards {
		bit := uint32(1) << (card / 4 & 31)
		suits[card%4] |= bit
		four |= thrice & bit; thrice |= twice & bit; twice |= once & bit; once |= bit
	}
	for _, suit := range suits {
		if bits.OnesCount32(suit) >= 5 {
			if run := straight(suit); run != 0 { return 8<<26 | run }
			return 5<<26 | top(suit, 5)
		}
	}
	if four != 0 { return 7<<26 | highest(four)<<13 | top(once&^four, 1) }
	three := uint32(1) << (highest(thrice) & 31)
	if thrice != 0 && twice&^three != 0 { return 6<<26 | highest(thrice)<<13 | highest(twice&^three) }
	if run := straight(once); run != 0 { return 4<<26 | run }
	if thrice != 0 { return 3<<26 | highest(thrice)<<13 | top(once&^three, 2) }
	pairs := top(twice, 2)
	if pairs&(pairs-1) != 0 { return 2<<26 | pairs<<13 | top(once&^pairs, 1) }
	if twice != 0 { return 1<<26 | pairs<<13 | top(once&^pairs, 3) }
	return top(once, 5)
}
func main() {
	var kinds [9]int
	wins, sum, last := 0, uint64(0), uint32(0)
	for i := range deck { deck[i] = byte(i) }
	for n := 0; n < N; n++ {
		for i := uint32(0); i < 7; i++ { j := i + next()%(52-i); deck[i], deck[j] = deck[j], deck[i] }
		value := valueOf(deck[:7])
		kinds[value>>26]++
		if value > last { wins++ }
		sum = sum*31 + uint64(value)
		last = value
	}
	for _, k := range kinds { fmt.Print(k, " ") }
	fmt.Println(wins, sum)
}
