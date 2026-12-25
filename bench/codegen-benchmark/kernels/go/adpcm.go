package main

import "fmt"

const N = 12000000

var steps = [89]int32{7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767}
var moves = [8]int32{-1, -1, -1, -1, 2, 4, 6, 8}
var sound, back [N]int16
var code [N / 2]uint8
var seed uint32 = 12345

type State struct{ value, index int32 }

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func clamp(x, low, high int32) int32 { if x < low { return low }; if x > high { return high }; return x }
func (s *State) move(c int32) {
	step := steps[s.index]
	diff := step >> 3
	if c&4 != 0 { diff += step }
	if c&2 != 0 { diff += step >> 1 }
	if c&1 != 0 { diff += step >> 2 }
	if c&8 != 0 { diff = -diff }
	s.value = clamp(s.value+diff, -32768, 32767)
	s.index = clamp(s.index+moves[c&7], 0, 88)
}
func (s *State) encode(x int32) int32 {
	step, diff, c := steps[s.index], x-s.value, int32(0)
	if diff < 0 { c = 8; diff = -diff }
	if diff >= step { c |= 4; diff -= step }
	if diff >= step>>1 { c |= 2; diff -= step >> 1 }
	if diff >= step>>2 { c |= 1 }
	s.move(c)
	return c
}
func main() {
	level, speed := int32(0), int32(0)
	for i := range sound {
		speed += int32(next()%401) - 200 - level/64
		speed -= speed / 16
		level = clamp(level+speed, -32768, 32767)
		sound[i] = int16(level)
	}
	var in, out State
	for i := range code { low := in.encode(int32(sound[i*2])); code[i] = uint8(low | in.encode(int32(sound[i*2+1]))<<4) }
	for i := range code { out.move(int32(code[i] & 15)); back[i*2] = int16(out.value); out.move(int32(code[i] >> 4)); back[i*2+1] = int16(out.value) }
	e, sum := int64(0), uint64(0)
	for i := range sound { d := int32(sound[i]) - int32(back[i]); if d < 0 { d = -d }; e += int64(d) }
	for i := range code { sum = sum*31 + uint64(code[i]) }
	fmt.Println(e, sum)
}
