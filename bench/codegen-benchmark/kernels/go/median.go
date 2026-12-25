package main

import "fmt"

const W, H = 2000, 1500

var image, out [H][W]uint8
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func order(a, b uint8) (uint8, uint8) { return min(a, b), max(a, b) }
func main() {
	for y := range image {
		for x := range image[y] { if next()%8 == 0 { image[y][x] = uint8(next()) } else { image[y][x] = uint8((x + y) / 4) } }
	}
	for pass := 0; pass < 20; pass++ {
		for y := 1; y < H-1; y++ {
			p, q, r, o := &image[y-1], &image[y], &image[y+1], &out[y]
			for x := 1; x < W-1; x++ {
				a, b, c := p[x-1], p[x], p[x+1]
				d, e, f := q[x-1], q[x], q[x+1]
				g, h, i := r[x-1], r[x], r[x+1]
				a, b = order(a, b); b, c = order(b, c); a, b = order(a, b)
				d, e = order(d, e); e, f = order(e, f); d, e = order(d, e)
				g, h = order(g, h); h, i = order(h, i); g, h = order(g, h)
				most, least := max(a, d, g), min(c, f, i)
				b, e = order(b, e); e = min(e, h); e = max(b, e)
				most, least = order(most, least); e = min(e, least)
				o[x] = max(most, e)
			}
		}
		for y := 1; y < H-1; y++ { copy(image[y][1:W-1], out[y][1:W-1]) }
	}
	sum := uint64(0)
	for y := range image { for _, x := range image[y] { sum = sum*31 + uint64(x) } }
	fmt.Println(sum)
}
