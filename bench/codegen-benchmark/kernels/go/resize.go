package main

import "fmt"

const W, H = 640, 480

var from [W * H * 4]uint8
var to [1280 * 960 * 4]uint8

func main() {
	seed, sum := uint32(12345), uint32(0)
	for i := range from { seed = seed*1664525 + 1013904223; from[i] = uint8(uint32(i>>4) + seed>>28) }
	for turn := 0; turn < 16; turn++ {
		w, h := 800+turn*32, 600+turn*24
		for y := 0; y < h; y++ {
			fy := y * ((H - 1) << 8) / h
			y0, wy := fy>>8, int32(fy&255)
			a, b, out := from[y0*W*4:], from[(y0+1)*W*4:], to[y*w*4:(y+1)*w*4]
			step, fx := ((W-1)<<16)/w, 0
			for x := 0; x < w; x++ {
				x0, wx := (fx>>16)*4, int32((fx>>8)&255)
				for c := 0; c < 4; c++ {
					top := int32(a[x0+c])*(256-wx) + int32(a[x0+4+c])*wx
					low := int32(b[x0+c])*(256-wx) + int32(b[x0+4+c])*wx
					out[x*4+c] = uint8((top*(256-wy) + low*wy + 32768) >> 16)
				}
				fx += step
			}
		}
		for i := 0; i < w*h*4; i += 997 { sum = sum*31 + uint32(to[i]) }
	}
	fmt.Println(sum)
}
