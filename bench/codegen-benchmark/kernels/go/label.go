package main

import "fmt"

const W = 1024
const H = 1024

var image [H][W]uint8
var labels [H][W]int32
var parents, sizes [W*H/2 + 2]int32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func find(x int32) int32 {
	for parents[x] != x { parents[x] = parents[parents[x]]; x = parents[x] }
	return x
}
func main() {
	sum := uint64(0)
	for round := uint32(0); round < 12; round++ {
		for y := range image { for x := range image[y] { image[y][x] = 0; if next()%100 < 47+round%6 { image[y][x] = 1 } } }
		for y := 1; y < H-1; y++ { for x := 1; x < W-1; x++ {
			n := 0
			for j := -1; j <= 1; j++ { for i := -1; i <= 1; i++ { n += int(image[y+j][x+i] & 1) } }
			if n >= 5 { image[y][x] |= 2 }
		} }
		count := int32(1)
		for y := 1; y < H-1; y++ { for x := 1; x < W-1; x++ {
			labels[y][x] = 0
			if image[y][x]&2 == 0 { continue }
			up, left := labels[y-1][x], labels[y][x-1]
			if up != 0 && left != 0 {
				a, b := find(up), find(left)
				if a < b { parents[b] = a; labels[y][x] = a } else { parents[a] = b; labels[y][x] = b }
			} else if up != 0 { labels[y][x] = up } else if left != 0 { labels[y][x] = left } else {
				parents[count] = count; labels[y][x] = count; count++
			}
		} }
		clear(sizes[:])
		for y := 1; y < H-1; y++ { for x := 1; x < W-1; x++ { if labels[y][x] != 0 { sizes[find(labels[y][x])]++ } } }
		areas, largest := int32(0), int32(0)
		for i := int32(1); i < count; i++ { if sizes[i] != 0 { areas++; if sizes[i] > largest { largest = sizes[i] } } }
		sum = sum*31 + uint64(areas)*1000003 + uint64(largest)
	}
	fmt.Println(sum)
}
