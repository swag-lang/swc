package main

import "fmt"

const M, Most = 31, 200000

type Node struct {
	count  int32
	leaf   bool
	keys   [M]uint32
	values [M]uint32
	kids   [M + 1]uint32
}

var nodes [Most]Node
var made int
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func newNode(leaf bool) uint32 { nodes[made].leaf = leaf; made++; return uint32(made - 1) }
func (n *Node) place(key uint32) int32 {
	low, high := int32(0), n.count
	for low < high { mid := (low + high) / 2; if n.keys[mid] < key { low = mid + 1 } else { high = mid } }
	return low
}
func (n *Node) split(at int32) {
	left := &nodes[n.kids[at]]
	index := newNode(left.leaf)
	right := &nodes[index]
	const half = M / 2
	right.count = M - half - 1
	copy(right.keys[:], left.keys[half+1:])
	copy(right.values[:], left.values[half+1:])
	if !left.leaf { copy(right.kids[:], left.kids[half+1:]) }
	left.count = half
	for i := n.count; i > at; i-- { n.keys[i] = n.keys[i-1]; n.values[i] = n.values[i-1]; n.kids[i+1] = n.kids[i] }
	n.keys[at] = left.keys[half]; n.values[at] = left.values[half]; n.kids[at+1] = index; n.count++
}
func insert(root uint32, key, value uint32) uint32 {
	if nodes[root].count == M { top := newNode(false); nodes[top].kids[0] = root; root = top; nodes[top].split(0) }
	n := &nodes[root]
	for {
		at := n.place(key)
		if at < n.count && n.keys[at] == key { n.values[at] += value; return root }
		if n.leaf {
			for i := n.count; i > at; i-- { n.keys[i] = n.keys[i-1]; n.values[i] = n.values[i-1] }
			n.keys[at] = key; n.values[at] = value; n.count++
			return root
		}
		if nodes[n.kids[at]].count == M {
			n.split(at)
			if n.keys[at] == key { n.values[at] += value; return root }
			if n.keys[at] < key { at++ }
		}
		n = &nodes[n.kids[at]]
	}
}
func find(n *Node, key uint32) *uint32 {
	for {
		at := n.place(key)
		if at < n.count && n.keys[at] == key { return &n.values[at] }
		if n.leaf { return nil }
		n = &nodes[n.kids[at]]
	}
}
func walk(n *Node, sum uint64) uint64 {
	for i := int32(0); i < n.count; i++ {
		if !n.leaf { sum = walk(&nodes[n.kids[i]], sum) }
		sum = sum*31 + uint64(n.keys[i]^n.values[i])
	}
	if n.leaf { return sum }
	return walk(&nodes[n.kids[n.count]], sum)
}
func main() {
	root := newNode(true)
	for i := uint32(0); i < 1000000; i++ { root = insert(root, next()%2000000, i) }
	found, sum := uint64(0), uint64(0)
	for i := 0; i < 1000000; i++ { if v := find(&nodes[root], next()%2000000); v != nil { found++; sum += uint64(*v) } }
	for i := 0; i < 10; i++ { sum = walk(&nodes[root], sum) }
	fmt.Println(made, found, sum)
}
