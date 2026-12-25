package main

import "fmt"

const N = 8000000

type Node struct {
	weight    uint32
	zero, one int32
}

var text, back [N]byte
var packed [N + 8]byte
var nodes [511]Node
var codes [256]uint64
var sizes [256]uint32
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func plant() int32 {
	var live [256]int32
	count, used := 0, int32(256)
	for i := range text { nodes[text[i]].weight++ }
	for i := 0; i < 256; i++ { nodes[i].zero, nodes[i].one = -1, -1; if nodes[i].weight != 0 { live[count] = int32(i); count++ } }
	for count > 1 {
		var pair [2]int32
		for k := range pair {
			least := 0
			for i := 1; i < count; i++ { if nodes[live[i]].weight < nodes[live[least]].weight { least = i } }
			pair[k] = live[least]
			count--
			live[least] = live[count]
		}
		nodes[used] = Node{nodes[pair[0]].weight + nodes[pair[1]].weight, pair[0], pair[1]}
		live[count] = used
		count++
		used++
	}
	return live[0]
}
func name(at int32, code uint64, size uint32) {
	if nodes[at].zero < 0 { codes[at] = code; sizes[at] = size; return }
	name(nodes[at].zero, code, size+1)
	name(nodes[at].one, code|uint64(1)<<size, size+1)
}
func encode() int {
	bits, held, o := uint64(0), uint32(0), 0
	for i := range text {
		bits |= codes[text[i]] << held
		held += sizes[text[i]]
		for held >= 8 { packed[o] = byte(bits); o++; bits >>= 8; held -= 8 }
	}
	if held != 0 { packed[o] = byte(bits); o++ }
	return o
}
func decode(root int32) {
	bit := 0
	for i := range back {
		at := root
		for nodes[at].zero >= 0 { if packed[bit>>3]>>(bit&7)&1 != 0 { at = nodes[at].one } else { at = nodes[at].zero }; bit++ }
		back[i] = byte(at)
	}
}
func main() {
	for i := range text { v := next() % 256; text[i] = byte(v * (next() % 256) * v >> 16) }
	root := plant()
	name(root, 0, 0)
	size := encode()
	decode(root)
	h := uint32(2166136261)
	for i := 0; i < size; i++ { h = (h ^ uint32(packed[i])) * 16777619 }
	ok := 0
	if text == back { ok = 1 }
	fmt.Println(size, h, ok)
}
