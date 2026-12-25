package main

import "fmt"

const KEYS = 200000

type Node struct{ key, rank, left, right uint32 }

var nodes [KEYS + 1]Node
var used uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func insert(at, key uint32) uint32 {
	if at == 0 { used++; nodes[used] = Node{key, next(), 0, 0}; return used }
	n := &nodes[at]
	if key < n.key {
		l := insert(n.left, key)
		n.left = l
		if nodes[l].rank > n.rank { n.left = nodes[l].right; nodes[l].right = at; return l }
	} else if key > n.key {
		r := insert(n.right, key)
		n.right = r
		if nodes[r].rank > n.rank { n.right = nodes[r].left; nodes[r].left = at; return r }
	}
	return at
}
func merge(a, b uint32) uint32 {
	if a == 0 { return b }
	if b == 0 { return a }
	if nodes[a].rank > nodes[b].rank { nodes[a].right = merge(nodes[a].right, b); return a }
	nodes[b].left = merge(a, nodes[b].left)
	return b
}
func erase(at, key uint32) uint32 {
	if at == 0 { return 0 }
	n := &nodes[at]
	if key == n.key { return merge(n.left, n.right) }
	if key < n.key { n.left = erase(n.left, key) } else { n.right = erase(n.right, key) }
	return at
}
func has(at, key uint32) bool {
	for at != 0 && nodes[at].key != key { if key < nodes[at].key { at = nodes[at].left } else { at = nodes[at].right } }
	return at != 0
}
func walk(at uint32, h uint64) uint64 {
	if at == 0 { return h }
	return walk(nodes[at].right, walk(nodes[at].left, h)*31+uint64(nodes[at].key))
}
func main() {
	root, found := uint32(0), 0
	for i := 0; i < KEYS; i++ { root = insert(root, next()%400000) }
	for i := 0; i < 1000000; i++ { if has(root, next()%400000) { found++ } }
	for i := 0; i < KEYS; i++ { root = erase(root, next()%400000) }
	fmt.Println(used, found, walk(root, 0))
}
