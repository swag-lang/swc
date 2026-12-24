package main

import "fmt"

const (Width = 1920; Height = 1080)

type Pixel struct{ r, g, b, a uint8 }

var image, other [Width * Height]Pixel
var weights = [5]uint32{1, 4, 6, 4, 1}

func clamp(v, most int) int { if v < 0 { return 0 }; if v > most { return most }; return v }

// Five weights that add to 16, along `dx` or `dy`.
func blur(to, from []Pixel, width, height, dx, dy int) {
	for y := 0; y < height; y++ { for x := 0; x < width; x++ {
		r, g, b, a := uint32(8), uint32(8), uint32(8), uint32(8)
		for k := 0; k < 5; k++ {
			p, w := from[clamp(y+(k-2)*dy, height-1)*width+clamp(x+(k-2)*dx, width-1)], weights[k]
			r += uint32(p.r) * w; g += uint32(p.g) * w; b += uint32(p.b) * w; a += uint32(p.a) * w
		}
		to[y*width+x] = Pixel{uint8(r >> 4), uint8(g >> 4), uint8(b >> 4), uint8(a >> 4)}
	} }
}

// Mixes `from` over `to` as a window over another one.
func mix(to, from []Pixel) {
	for i := range to {
		f, t := from[i], &to[i]
		a := uint32(f.a)
		n := 255 - a
		t.r = uint8((uint32(f.r)*a + uint32(t.r)*n + 127) / 255); t.g = uint8((uint32(f.g)*a + uint32(t.g)*n + 127) / 255)
		t.b = uint8((uint32(f.b)*a + uint32(t.b)*n + 127) / 255); t.a = uint8(a + uint32(t.a)*n/255)
	}
}
func main() {
	s := uint32(1)
	for i := range image { s = s*1664525 + 1013904223; image[i] = Pixel{uint8(s >> 24), uint8(s >> 16), uint8(i >> 3), uint8(i / Width)} }
	for r := 0; r < 6; r++ { blur(other[:], image[:], Width, Height, 1, 0); blur(image[:], other[:], Width, Height, 0, 1); mix(image[:], other[:]) }
	h := uint64(1469598103934665603)
	for _, p := range image { h = (h ^ uint64(uint32(p.r)|uint32(p.g)<<8|uint32(p.b)<<16|uint32(p.a)<<24)) * 1099511628211 }
	fmt.Println(h)
}
