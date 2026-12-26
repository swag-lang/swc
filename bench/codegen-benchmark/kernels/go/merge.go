package main

import "fmt"

const N = 1000000

type Item struct { key, value uint32; weight float32 }

var items, other [N]Item
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func sort(a, b []Item) {
	n := len(a)
	if n <= 12 {
		for i := 1; i < n; i++ {
			x, j := a[i], i
			for j > 0 && x.key < a[j-1].key { a[j] = a[j-1]; j-- }
			a[j] = x
		}
		return
	}
	half := n / 2
	sort(a[:half], b); sort(a[half:], b)
	if a[half-1].key <= a[half].key { return }
	copy(b[:half], a[:half])
	i, j, k := 0, half, 0
	for i < half && j < n { if a[j].key < b[i].key { a[k] = a[j]; j++ } else { a[k] = b[i]; i++ }; k++ }
	for i < half { a[k] = b[i]; k++; i++ }
}
func main() {
	sum := uint64(0)
	for round := 0; round < 4; round++ {
		for i := range items { items[i] = Item{next() % 100000, uint32(i), float32(i & 255)} }
		sort(items[:], other[:])
		for i := range items { x := &items[i]; sum = sum*31 + uint64(x.key)*7 + uint64(x.value) + uint64(x.weight) }
	}
	fmt.Println(sum)
}
