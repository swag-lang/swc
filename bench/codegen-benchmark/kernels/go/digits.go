package main

import "fmt"

const N = 1000000
const pairs = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869" +
	"707172737475767778798081828384858687888990919293949596979899"

var values [N]uint64
var text [N * 21]byte
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func put(at int, x uint64) int {
	n := 1
	for y := x; y >= 10; y /= 10 { n++ }
	end := at + n
	q := end
	for x >= 100 { two := x % 100 * 2; x /= 100; q -= 2; text[q+1] = pairs[two+1]; text[q] = pairs[two] }
	if x >= 10 { text[q-1] = pairs[x*2+1]; text[q-2] = pairs[x*2] } else { text[q-1] = byte('0' + x) }
	return end
}
func main() {
	for i := range values { x := uint64(next()) << 40; x |= uint64(next()) << 20; x |= uint64(next()); values[i] = x >> (next() % 64) }
	sum, size := uint64(0), 0
	for round := 0; round < 6; round++ {
		end := 0
		for _, x := range values { end = put(end, x); text[end] = '\n'; end++ }
		size += end
		for p := 0; p < end; p++ {
			x := uint64(0)
			for text[p] >= '0' && text[p] <= '9' { x = x*10 + uint64(text[p]-'0'); p++ }
			sum = sum*31 + x
		}
		values[round*1000] ^= 0xFFFF
	}
	fmt.Println(size, sum)
}
