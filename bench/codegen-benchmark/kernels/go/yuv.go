package main

import "fmt"

const W = 1280
const H = 720

var image, back [W * H * 4]uint8
var luma [W * H]uint8
var blue, red [W * H / 4]uint8

func clamp(x int32) uint8 { if x < 0 { return 0 }; if x > 255 { return 255 }; return uint8(x) }
func split() {
	for y := 0; y < H; y++ { for x := 0; x < W; x++ {
		p := image[(y*W+x)*4:][:4]
		luma[y*W+x] = uint8((66*int32(p[0])+129*int32(p[1])+25*int32(p[2])+128)/256 + 16)
	} }
	for y := 0; y < H/2; y++ { for x := 0; x < W/2; x++ {
		p, q := image[(y*W+x)*8:][:8], image[(y*W+x)*8+W*4:][:8]
		r := int32(p[0]) + int32(p[4]) + int32(q[0]) + int32(q[4])
		g := int32(p[1]) + int32(p[5]) + int32(q[1]) + int32(q[5])
		b := int32(p[2]) + int32(p[6]) + int32(q[2]) + int32(q[6])
		blue[y*W/2+x] = uint8((-38*r-74*g+112*b+512)>>10 + 128)
		red[y*W/2+x] = uint8((112*r-94*g-18*b+512)>>10 + 128)
	} }
}
func join() {
	for y := 0; y < H; y++ { for x := 0; x < W; x++ {
		half := y/2*(W/2) + x/2
		c, d, e := 298*(int32(luma[y*W+x])-16)+128, int32(blue[half])-128, int32(red[half])-128
		p := back[(y*W+x)*4:][:4]
		p[0] = clamp((c + 409*e) >> 8); p[1] = clamp((c - 100*d - 208*e) >> 8); p[2] = clamp((c + 516*d) >> 8); p[3] = 255
	} }
}
func main() {
	for i := 0; i < W*H; i++ { image[i*4] = uint8(i * 3); image[i*4+1] = uint8(i/W + i); image[i*4+2] = uint8(i * i >> 8); image[i*4+3] = 255 }
	sum := uint64(0)
	for round := 0; round < 60; round++ {
		split(); join()
		for i := round; i < W*H*4; i += 997 { sum = sum*31 + uint64(back[i]) }
		image[round*5000] ^= 255
	}
	fmt.Println(sum)
}
