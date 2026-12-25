package main

import "fmt"

const N = 8000000

var text, again [N * 4]uint8
var units [N * 2]uint16
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func encode(to []uint8, at int, c uint32) int {
	if c < 0x80 { to[at] = uint8(c); return at + 1 }
	if c < 0x800 { to[at] = uint8(0xC0 | c>>6); to[at+1] = uint8(0x80 | c&63); return at + 2 }
	if c < 0x10000 {
		to[at] = uint8(0xE0 | c>>12); to[at+1] = uint8(0x80 | c>>6&63); to[at+2] = uint8(0x80 | c&63)
		return at + 3
	}
	to[at] = uint8(0xF0 | c>>18); to[at+1] = uint8(0x80 | c>>12&63); to[at+2] = uint8(0x80 | c>>6&63); to[at+3] = uint8(0x80 | c&63)
	return at + 4
}

type Letter struct {
	code uint32
	size int
}

func decode(from []uint8, at, end int) Letter {
	bad := Letter{0xFFFD, 1}
	a := uint32(from[at])
	if a < 0x80 { return Letter{a, 1} }
	if a < 0xC2 || a > 0xF4 { return bad }
	size := 4
	if a < 0xE0 { size = 2 } else if a < 0xF0 { size = 3 }
	if at+size > end { return bad }
	code := a & (0x7F >> size)
	for i := 1; i < size; i++ {
		b := uint32(from[at+i])
		if b&0xC0 != 0x80 { return bad }
		code = code<<6 | b&63
	}
	if size == 3 && code < 0x800 || size == 4 && code < 0x10000 || code >= 0xD800 && code < 0xE000 || code > 0x10FFFF { return bad }
	return Letter{code, size}
}
func main() {
	size := 0
	for i := 0; i < N; i++ {
		kind := uint32(0)
		if i%64 >= 40 { kind = next() % 16 }
		c := next()
		if kind < 8 { c = 32 + c%95 } else if kind < 12 { c = 0x400 + c%256 } else if kind < 15 { c = 0x4E00 + c%20000 } else { c = 0x1F600 + c%80 }
		size = encode(text[:], size, c)
	}
	for i := 0; i < 1000; i++ { text[next()%uint32(size)] = 0xFF }
	sum, count, bad, length := uint64(0), 0, 0, 0
	for at := 0; at < size; {
		l := decode(text[:], at, size)
		at += l.size
		if l.code == 0xFFFD { bad++ }
		if l.code < 0x10000 { units[count] = uint16(l.code); count++ } else {
			units[count] = uint16(0xD7C0 + l.code>>10); units[count+1] = uint16(0xDC00 | l.code&0x3FF); count += 2
		}
	}
	for i := 0; i < count; {
		c := uint32(units[i])
		i++
		if c >= 0xD800 && c < 0xDC00 { c = (c-0xD7C0)<<10 + (uint32(units[i]) - 0xDC00); i++ }
		length = encode(again[:], length, c)
	}
	for i := 0; i < length; i++ { sum = sum*31 + uint64(again[i]) }
	fmt.Println(size, count, bad, length, sum)
}
