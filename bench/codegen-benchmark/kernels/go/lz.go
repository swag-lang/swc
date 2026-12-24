package main

import ("bytes"; "fmt")

const N = 16000000

var text, back [N]byte
var packed [N + N/8]byte
var table [65536]uint32
var words [4096][8]byte
var sizes [4096]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }

// Writes the words of a small language, the first ones being the most frequent.
func writeText() {
	for i := range words { sizes[i] = 2 + next()%7; for k := range words[i] { words[i][k] = 'a' + byte(next()%26) } }
	at := 0
	for at < N {
		first := next() % 4096
		w := first * (next() % 4096) >> 12
		for k := uint32(0); k < sizes[w] && at < N; k++ { text[at] = words[w][k]; at++ }
		if at < N { text[at] = ' '; at++ }
	}
}
func read32(i int) uint32 { return uint32(text[i]) | uint32(text[i+1])<<8 | uint32(text[i+2])<<16 | uint32(text[i+3])<<24 }
func putLength(o, n int) int { for n >= 255 { packed[o] = 255; o++; n -= 255 }; packed[o] = byte(n); return o + 1 }
func putRun(o, from, count int) int {
	if count >= 15 { o = putLength(o, count-15) }
	for k := 0; k < count; k++ { packed[o+k] = text[from+k] }
	return o + count
}
func compress() int {
	i, start, o := 0, 0, 0
	for i+12 < N {
		v := read32(i)
		h := v * 2654435761 >> 16
		from := int(table[h]) - 1
		table[h] = uint32(i + 1)
		if from < 0 || i-from > 65535 || read32(from) != v { i++; continue }
		size, run := 4, i-start
		for i+size < N-5 && text[from+size] == text[i+size] { size++ }
		packed[o] = byte(min(run, 15)<<4 | min(size-4, 15))
		o = putRun(o+1, start, run)
		packed[o] = byte(i - from)
		packed[o+1] = byte((i - from) >> 8)
		o += 2
		if size-4 >= 15 { o = putLength(o, size-4-15) }
		i += size
		start = i
	}
	packed[o] = byte(min(N-start, 15) << 4)
	return putRun(o+1, start, N-start)
}
func readLength(i int) (int, int) { n := 0; for packed[i] == 255 { n += 255; i++ }; return n + int(packed[i]), i + 1 }
func expand(count int) int {
	i, o := 0, 0
	for i < count {
		token := int(packed[i])
		i++
		run, size, more := token>>4, token&15+4, 0
		if run == 15 { more, i = readLength(i); run += more }
		for k := 0; k < run; k++ { back[o+k] = packed[i+k] }
		i += run
		o += run
		if i >= count { break }
		far := int(packed[i]) | int(packed[i+1])<<8
		i += 2
		if size == 19 { more, i = readLength(i); size += more }
		for k := 0; k < size; k++ { back[o+k] = back[o+k-far] }
		o += size
	}
	return o
}
func main() {
	writeText()
	count, size := 0, 0
	for r := 0; r < 3; r++ { clear(table[:]); count = compress(); size = expand(count) }
	h := uint32(2166136261)
	for _, b := range packed[:count] { h = (h ^ uint32(b)) * 16777619 }
	ok := 0
	if size == N && bytes.Equal(text[:], back[:]) { ok = 1 }
	fmt.Println(count, h, ok)
}
