package main

import "fmt"

const N = 3000000

var box [256]uint8
var tables [4][256]uint32
var keys [44]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func twice(x uint8) uint8 { if x&128 != 0 { return x<<1 ^ 0x1B }; return x << 1 }
func prepare() {
	p, q := uint8(1), uint8(1)
	for {
		p ^= twice(p)
		q ^= q << 1
		q ^= q << 2
		q ^= q << 4
		if q&128 != 0 { q ^= 9 }
		x := uint32(q) * 257
		box[p] = uint8(uint32(q) ^ x>>7 ^ x>>6 ^ x>>5 ^ x>>4 ^ 0x63)
		if p == 1 { break }
	}
	box[0] = 0x63
	for i := range box {
		s := box[i]
		d := twice(s)
		w := uint32(d)<<24 | uint32(s)<<16 | uint32(s)<<8 | uint32(d^s)
		for t := range tables { tables[t][i] = w; w = w>>8 | w<<24 }
	}
}
func last(a, b, c, d uint32) uint32 { return uint32(box[a>>24])<<24 | uint32(box[b>>16&255])<<16 | uint32(box[c>>8&255])<<8 | uint32(box[d&255]) }
func mix(a, b, c, d uint32) uint32 { return tables[0][a>>24] ^ tables[1][b>>16&255] ^ tables[2][c>>8&255] ^ tables[3][d&255] }
func expand(key [4]uint32) {
	round := uint8(1)
	copy(keys[:], key[:])
	for i := 4; i < 44; i++ {
		w := keys[i-1]
		if i%4 == 0 { w = w<<8 | w>>24; w = last(w, w, w, w) ^ uint32(round)<<24; round = twice(round) }
		keys[i] = keys[i-4] ^ w
	}
}
func encrypt(b *[4]uint32) {
	s0, s1, s2, s3 := b[0]^keys[0], b[1]^keys[1], b[2]^keys[2], b[3]^keys[3]
	for r := 4; r < 40; r += 4 {
		t0, t1 := mix(s0, s1, s2, s3)^keys[r], mix(s1, s2, s3, s0)^keys[r+1]
		t2, t3 := mix(s2, s3, s0, s1)^keys[r+2], mix(s3, s0, s1, s2)^keys[r+3]
		s0, s1, s2, s3 = t0, t1, t2, t3
	}
	b[0], b[1] = last(s0, s1, s2, s3)^keys[40], last(s1, s2, s3, s0)^keys[41]
	b[2], b[3] = last(s2, s3, s0, s1)^keys[42], last(s3, s0, s1, s2)^keys[43]
}
func main() {
	check, chain := [4]uint32{0x6BC1BEE2, 0x2E409F96, 0xE93D7E11, 0x7393172A}, [4]uint32{}
	prepare()
	expand([4]uint32{0x2B7E1516, 0x28AED2A6, 0xABF71588, 0x09CF4F3C})
	encrypt(&check)
	for i := 0; i < N; i++ { for k := range chain { chain[k] ^= next() }; encrypt(&chain) }
	sum := uint64(0)
	for i := uint32(0); i < N; i++ { b := [4]uint32{1, 2, 3, i}; encrypt(&b); sum = sum*31 + uint64(b[0]^b[1]^b[2]^b[3]) }
	fmt.Printf("%d %d %d\n", check[0], chain[0]^chain[1]^chain[2]^chain[3], sum)
}
