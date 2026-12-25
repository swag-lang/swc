package main

import "fmt"

var limbs [16384]uint32
var count = 1

func multiply(by uint32) {
	carry := uint64(0)
	for i := 0; i < count; i++ { carry += uint64(limbs[i]) * uint64(by); limbs[i] = uint32(carry); carry >>= 32 }
	if carry != 0 { limbs[count] = uint32(carry); count++ }
}
func divide(by uint32) uint32 {
	rest := uint64(0)
	for i := count - 1; i >= 0; i-- { rest = rest<<32 | uint64(limbs[i]); limbs[i] = uint32(rest / uint64(by)); rest %= uint64(by) }
	for count > 0 && limbs[count-1] == 0 { count-- }
	return uint32(rest)
}
func main() {
	limbs[0] = 1
	for i := uint32(2); i <= 20000; i++ { multiply(i) }
	digits, sum := 0, 0
	for count > 0 {
		part := divide(1000000000)
		for k := 0; k < 9 && (count > 0 || part != 0); k++ { sum += int(part % 10); part /= 10; digits++ }
	}
	fmt.Println(digits, sum)
}
