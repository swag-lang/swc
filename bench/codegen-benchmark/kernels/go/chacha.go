package main

import ("fmt"; "math/bits")

const N = 1 << 20

var text [N]byte

func quarter(a, b, c, d uint32) (uint32, uint32, uint32, uint32) {
	a += b; d = bits.RotateLeft32(d^a, 16)
	c += d; b = bits.RotateLeft32(b^c, 12)
	a += b; d = bits.RotateLeft32(d^a, 8)
	c += d; b = bits.RotateLeft32(b^c, 7)
	return a, b, c, d
}
func encrypt(state *[16]uint32) {
	for at := 0; at < N; at += 64 {
		x := *state
		for i := 0; i < 10; i++ {
			x[0], x[4], x[8], x[12] = quarter(x[0], x[4], x[8], x[12])
			x[1], x[5], x[9], x[13] = quarter(x[1], x[5], x[9], x[13])
			x[2], x[6], x[10], x[14] = quarter(x[2], x[6], x[10], x[14])
			x[3], x[7], x[11], x[15] = quarter(x[3], x[7], x[11], x[15])
			x[0], x[5], x[10], x[15] = quarter(x[0], x[5], x[10], x[15])
			x[1], x[6], x[11], x[12] = quarter(x[1], x[6], x[11], x[12])
			x[2], x[7], x[8], x[13] = quarter(x[2], x[7], x[8], x[13])
			x[3], x[4], x[9], x[14] = quarter(x[3], x[4], x[9], x[14])
		}
		for i := 0; i < 16; i++ {
			word := x[i] + state[i]
			text[at+i*4] ^= byte(word); text[at+i*4+1] ^= byte(word >> 8)
			text[at+i*4+2] ^= byte(word >> 16); text[at+i*4+3] ^= byte(word >> 24)
		}
		state[12]++
	}
}
func main() {
	state := [16]uint32{0x61707865, 0x3320646e, 0x79622d32, 0x6b206574}
	for i := uint32(4); i < 12; i++ { state[i] = 0x03020100 + (i-4)*0x04040404 }
	for i := range text { text[i] = byte(i*7 + i>>9) }
	for round := uint32(0); round < 80; round++ { state[13] = round; encrypt(&state) }
	sum := uint64(0)
	for _, c := range text { sum = sum*31 + uint64(c) }
	fmt.Println(state[12], sum)
}
