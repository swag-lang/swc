package main

import "fmt"

const Side = 1024
const Cells = Side * Side

var cost [Cells]uint8
var best [Cells]uint32
var heap [4 * Cells]uint64 // Distance in the high half, cell in the low one
var count int

func push(v uint64) {
	i := count
	count++
	for i > 0 { up := (i - 1) >> 1; if heap[up] <= v { break }; heap[i] = heap[up]; i = up }
	heap[i] = v
}
func pop() uint64 {
	top := heap[0]
	count--
	v, i := heap[count], 0
	for {
		k := 2*i + 1
		if k >= count { break }
		if k+1 < count && heap[k+1] < heap[k] { k++ }
		if heap[k] >= v { break }
		heap[i] = heap[k]
		i = k
	}
	heap[i] = v
	return top
}
func visit(cell int, from uint32) {
	if cost[cell] == 0 { return }
	d := from + uint32(cost[cell])
	if d < best[cell] { best[cell] = d; push(uint64(d)<<32 | uint64(cell)) }
}
func search(start, goal int) uint32 {
	for i := range best { best[i] = 0xFFFFFFFF }
	count = 0
	best[start] = 0
	push(uint64(start))
	for count > 0 {
		v := pop()
		d, cell := uint32(v>>32), int(v&0xFFFFFFFF)
		if cell == goal { return d }
		if d > best[cell] { continue }
		x := cell & (Side - 1)
		if x > 0 { visit(cell-1, d) }
		if x < Side-1 { visit(cell+1, d) }
		if cell >= Side { visit(cell-Side, d) }
		if cell < Cells-Side { visit(cell+Side, d) }
	}
	return 0
}
func main() {
	s := uint32(7)
	for i := range cost { s = s*1664525 + 1013904223; v := s >> 16; if v%4 != 0 { cost[i] = uint8(1 + v%9) } }
	sum, found := uint64(0), 0
	for i := 0; i < 8; i++ {
		start, goal := 517*Side+13+i*40, (60+i*110)*Side+990-i*7
		cost[start] = 1
		cost[goal] = 1
		d := search(start, goal)
		sum = sum*31 + uint64(d)
		if d != 0 { found++ }
	}
	fmt.Println(sum, found)
}
