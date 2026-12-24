package main

import "fmt"

const N = 8000000

type Word struct{ at, size uint32 }

var text [N]byte
var words [2000000]Word
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func letter(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }
func lower(c byte) byte { if c >= 'A' && c <= 'Z' { return c + 32 }; return c }
func compare(a, b Word) int32 {
	for i := uint32(0); i < min(a.size, b.size); i++ { d := int32(lower(text[a.at+i])) - int32(lower(text[b.at+i])); if d != 0 { return d } }
	return int32(a.size) - int32(b.size)
}
func sort(lo, hi int) {
	for lo < hi {
		p, i, j := words[(lo+hi)>>1], lo, hi
		for i <= j {
			for compare(words[i], p) < 0 { i++ }
			for compare(words[j], p) > 0 { j-- }
			if i <= j { words[i], words[j] = words[j], words[i]; i++; j-- }
		}
		if j-lo < hi-i { sort(lo, j); lo = i } else { sort(i, hi); hi = j }
	}
}
func main() {
	for i := range text {
		v := next() % 128
		switch { case v < 100: text[i] = 'a' + byte(v%5*(v%3+1)); case v < 110: text[i] = 'A' + byte(v%12); case v < 125: text[i] = ' '; default: text[i] = '.' }
	}
	count, i := 0, 0
	for i < N {
		for i < N && !letter(text[i]) { i++ }
		at := i
		for i < N && letter(text[i]) { i++ }
		if i > at { words[count] = Word{uint32(at), uint32(i - at)}; count++ }
	}
	sort(0, count-1)
	kinds, most, run, sum := 0, 0, 0, uint64(0)
	for k := 0; k < count; k++ {
		if k > 0 && compare(words[k-1], words[k]) == 0 { run++ } else { run = 1; kinds++ }
		most = max(most, run)
		sum += uint64(words[k].size) * uint64(k&1023)
	}
	fmt.Println(count, kinds, most, sum)
}
