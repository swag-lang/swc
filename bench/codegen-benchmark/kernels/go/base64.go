package main

import "fmt"

const N = 24000000
const letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

var data, back [N]uint8
var text [N / 3 * 4]uint8
var values [256]uint8
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func encode(from, to []uint8) int {
	at := 0
	for i := 0; i+2 < len(from); i += 3 {
		v := uint32(from[i])<<16 | uint32(from[i+1])<<8 | uint32(from[i+2])
		to[at] = letters[v>>18]
		to[at+1] = letters[v>>12&63]
		to[at+2] = letters[v>>6&63]
		to[at+3] = letters[v&63]
		at += 4
	}
	return at
}
func decode(from, to []uint8) int {
	at := 0
	for i := 0; i+3 < len(from); i += 4 {
		a, b, c, d := values[from[i]], values[from[i+1]], values[from[i+2]], values[from[i+3]]
		if (a|b|c|d)&0x80 != 0 { return -1 }
		v := uint32(a)<<18 | uint32(b)<<12 | uint32(c)<<6 | uint32(d)
		to[at] = uint8(v >> 16)
		to[at+1] = uint8(v >> 8)
		to[at+2] = uint8(v)
		at += 3
	}
	return at
}
func main() {
	for i := range values { values[i] = 255 }
	for i := 0; i < 64; i++ { values[letters[i]] = uint8(i) }
	for i := range data { data[i] = uint8(next()) }
	size, done, sum := 0, 0, uint64(0)
	for round := 0; round < 8; round++ {
		size = encode(data[:], text[:])
		done = decode(text[:], back[:])
		for i := 0; i < done; i++ { if back[i] == data[i] { sum++ } }
		sum = sum*3 + uint64(text[round*1000])
		data[round] ^= 1
	}
	fmt.Println(size, done, sum)
}
