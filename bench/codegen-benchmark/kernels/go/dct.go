package main

import "fmt"

const W = 1024
const H = 1024

var image, result [W * H]uint8
var table [8][8]int32
var steps [64]int32
var zigzag [64]uint8
var seed uint32 = 12345
var c = [9]int32{2048, 2009, 1892, 1703, 1448, 1138, 784, 400, 0}

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func cosine(a int) int32 {
	a &= 31
	if a <= 8 { return c[a] }
	if a <= 16 { return -c[16-a] }
	if a <= 24 { return -c[a-16] }
	return c[32-a]
}
func forward(from []uint8, into *[64]int32) {
	var half [64]int32
	for y := 0; y < 8; y++ {
		for k := 0; k < 8; k++ {
			s := int32(0)
			for x := 0; x < 8; x++ { s += (int32(from[y*W+x]) - 128) * table[k][x] }
			half[y*8+k] = (s + 128) >> 8
		}
	}
	for x := 0; x < 8; x++ {
		for k := 0; k < 8; k++ {
			s := int32(0)
			for y := 0; y < 8; y++ { s += half[y*8+x] * table[k][y] }
			into[k*8+x] = (s + 32768) >> 16
		}
	}
}
func backward(from *[64]int32, into []uint8) {
	var half [64]int32
	for x := 0; x < 8; x++ {
		for y := 0; y < 8; y++ {
			s := int32(0)
			for k := 0; k < 8; k++ { s += from[k*8+x] * table[k][y] }
			half[y*8+x] = (s + 128) >> 8
		}
	}
	for y := 0; y < 8; y++ {
		for x := 0; x < 8; x++ {
			s := int32(0)
			for k := 0; k < 8; k++ { s += half[y*8+k] * table[k][x] }
			s = (s+32768)>>16 + 128
			if s < 0 { s = 0 } else if s > 255 { s = 255 }
			into[y*W+x] = uint8(s)
		}
	}
}
func main() {
	for k := 0; k < 8; k++ { for x := 0; x < 8; x++ { if k == 0 { table[k][x] = 1448 } else { table[k][x] = cosine((2*x + 1) * k) } } }
	at := 0
	for d := 0; d < 15; d++ {
		for i := 0; i <= d; i++ {
			y := d - i
			if d&1 != 0 { y = i }
			x := d - y
			if x < 8 && y < 8 { zigzag[at] = uint8(y*8 + x); at++ }
		}
	}
	for i := range steps { steps[i] = int32(6 + (i/8+i%8)*4) }
	level := int32(0)
	for y := 0; y < H; y++ {
		for x := 0; x < W; x++ {
			level += int32(next()%17) - 8
			if level < -40 { level = -40 } else if level > 40 { level = 40 }
			image[y*W+x] = uint8(int32((x^y)&127) + 64 + level)
		}
	}
	sum, fault, runs, coded := uint64(0), uint64(0), int64(0), int64(0)
	for round := int32(0); round < 8; round++ {
		for y := 0; y < H; y += 8 {
			for x := 0; x < W; x += 8 {
				var block, back [64]int32
				forward(image[y*W+x:], &block)
				run := int32(0)
				for i := 0; i < 64; i++ {
					k := zigzag[i]
					step, v := steps[k]+round*2, block[k]
					if v < 0 { v -= step / 2 } else { v += step / 2 }
					q := v / step
					back[k] = q * step
					if q == 0 { run++; continue }
					sum = sum*31 + uint64(int64(q*64+run)); runs += int64(run); run = 0; coded++
				}
				backward(&back, result[y*W+x:])
			}
		}
		for i := range image { d := int32(image[i]) - int32(result[i]); fault += uint64(int64(d * d)) }
	}
	fmt.Println(runs, coded, fault, sum)
}
