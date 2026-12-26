package main

import (
	"fmt"
	"math/bits"
)

const inner = 0x7E7E7E7E7E7E7E7E

var steps = [4]uint{1, 8, 7, 9}
var nodes = 0

func movesOf(own, other uint64) uint64 {
	result := uint64(0)
	for _, s := range steps {
		mask := other
		if s != 8 { mask &= inner }
		up, down := mask&(own<<s), mask&(own>>s)
		for i := 0; i < 5; i++ { up |= mask & (up << s); down |= mask & (down >> s) }
		result |= (up << s) | (down >> s)
	}
	return result &^ (own | other)
}
func flipsOf(own, other uint64, place int) uint64 {
	stone, result := uint64(1)<<uint(place), uint64(0)
	for _, s := range steps {
		mask := other
		if s != 8 { mask &= inner }
		row, at := uint64(0), (stone<<s)&mask
		for at != 0 { row |= at; at <<= s; if at&own != 0 { result |= row; break }; at &= mask }
		row, at = 0, (stone>>s)&mask
		for at != 0 { row |= at; at >>= s; if at&own != 0 { result |= row; break }; at &= mask }
	}
	return result
}
func valueOf(own, other uint64) int32 {
	const corners = 0x8100000000000081
	r := bits.OnesCount64(movesOf(own, other)) - bits.OnesCount64(movesOf(other, own))
	r += 8 * (bits.OnesCount64(own&corners) - bits.OnesCount64(other&corners))
	return int32(r*4 + bits.OnesCount64(own) - bits.OnesCount64(other))
}
func search(own, other uint64, depth, alpha, beta int32, passed bool) int32 {
	nodes++
	if depth == 0 { return valueOf(own, other) }
	moves := movesOf(own, other)
	if moves == 0 {
		if passed { return int32(1000 * (bits.OnesCount64(own) - bits.OnesCount64(other))) }
		return -search(other, own, depth-1, -beta, -alpha, true)
	}
	for moves != 0 {
		place := bits.TrailingZeros64(moves)
		moves &= moves - 1
		flips := flipsOf(own, other, place)
		score := -search(other^flips, own^flips^(1<<uint(place)), depth-1, -beta, -alpha, false)
		if score > alpha { alpha = score; if alpha >= beta { break } }
	}
	return alpha
}
func main() {
	own, other := uint64(0x0000000810000000), uint64(0x0000001008000000)
	seed, sum := uint32(12345), int64(0)
	for turn := 0; turn < 24; turn++ {
		moves := movesOf(own, other)
		if moves == 0 { own, other = other, own; continue }
		sum = sum*31 + int64(search(own, other, 7, -100000, 100000, false))
		seed = seed*1664525 + 1013904223
		for skip := (seed >> 8) % uint32(bits.OnesCount64(moves)); skip > 0; skip-- { moves &= moves - 1 }
		place := bits.TrailingZeros64(moves)
		flips := flipsOf(own, other, place)
		own, other = other^flips, own^flips^(1<<uint(place))
	}
	fmt.Println(nodes, sum)
}
