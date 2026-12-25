package main

import (
	"encoding/binary"
	"fmt"
)

const N = 32000000

var data [N]byte
var table [8][256]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func crc(p []byte) uint32 {
	c := uint32(0xFFFFFFFF)
	for len(p) >= 8 {
		a, b := binary.LittleEndian.Uint32(p)^c, binary.LittleEndian.Uint32(p[4:])
		c = table[7][a&255] ^ table[6][a>>8&255] ^ table[5][a>>16&255] ^ table[4][a>>24] ^
			table[3][b&255] ^ table[2][b>>8&255] ^ table[1][b>>16&255] ^ table[0][b>>24]
		p = p[8:]
	}
	for _, x := range p { c = c>>8 ^ table[0][byte(c)^x] }
	return ^c
}
func main() {
	for i := range table[0] {
		c := uint32(i)
		for k := 0; k < 8; k++ { if c&1 != 0 { c = c>>1 ^ 0xEDB88320 } else { c >>= 1 } }
		table[0][i] = c
	}
	for i := 0; i < 256; i++ { for k := 1; k < 8; k++ { table[k][i] = table[k-1][i]>>8 ^ table[0][table[k-1][i]&255] } }
	for i := range data { data[i] = byte(next()) }
	sum := uint64(0)
	for i := 0; i < 12; i++ { sum = sum*31 + uint64(crc(data[i:N-i*2])) }
	fmt.Println(sum)
}
