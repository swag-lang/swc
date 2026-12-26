package main

import "fmt"

const N = 2000000

var values [N]uint64
var packed [N * 10]byte
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func put(at int, x uint64) int {
	for x >= 128 { packed[at] = byte(x | 128); at++; x >>= 7 }
	packed[at] = byte(x)
	return at + 1
}
func get(at int) (int, uint64) {
	value, shift := uint64(0), 0
	for packed[at]&128 != 0 { value |= uint64(packed[at]&127) << shift; at++; shift += 7 }
	return at + 1, value | uint64(packed[at])<<shift
}
func main() {
	for i := range values { x := uint64(next())<<24; x |= uint64(next()); values[i] = x >> (next() % 48) }
	sum, size := uint64(0), 0
	for round := 0; round < 10; round++ {
		end, last := 0, int64(0)
		for _, value := range values {
			d := int64(value) - last; last = int64(value)
			end = put(end, uint64(d)<<1^uint64(d>>63))
		}
		size += end; last = 0
		for at := 0; at < end; {
			var x uint64
			at, x = get(at)
			last += int64(x>>1 ^ -(x & 1)); sum = sum*31 + uint64(last)
		}
		values[round*1000] ^= 0xFFFF
	}
	fmt.Println(size, sum)
}
