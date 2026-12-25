package main

import "fmt"

const Words = 200000
const Nodes = 1200000

type Node struct {
	next  [26]int32
	count int32
}

var nodes [Nodes]Node
var made int32 = 1
var seed uint32 = 12345

func next() uint32 {
	seed = seed*1664525 + 1013904223
	return seed >> 8
}

func word(into *[16]byte) int {
	size := 2 + int(next()%6)
	for i := 0; i < size; i++ {
		a := next() % 26
		into[i] = byte('a' + a*(next()%26)/26)
	}
	into[size] = 0
	return size
}

func add(s []byte) {
	at := int32(0)
	for _, c := range s {
		to := &nodes[at].next[c-'a']
		if *to == 0 {
			*to = made
			made++
		}
		at = *to
	}
	nodes[at].count++
}

func find(s []byte) int32 {
	at := int32(0)
	for _, c := range s {
		at = nodes[at].next[c-'a']
		if at == 0 {
			return 0
		}
	}
	return nodes[at].count
}

func total(at, depth int32) int64 {
	n := &nodes[at]
	sum := int64(n.count) * int64(depth)
	for _, i := range n.next {
		if i != 0 {
			sum += total(i, depth+1)
		}
	}
	return sum
}

func main() {
	var text [16]byte
	found, size := int64(0), int64(0)
	for i := 0; i < Words; i++ {
		n := word(&text)
		size += int64(n)
		add(text[:n])
	}
	for i := 0; i < Words*8; i++ {
		n := word(&text)
		found += int64(find(text[:n]))
	}
	sum := int64(0)
	for i := int32(0); i < 4; i++ {
		sum += total(0, i)
	}
	fmt.Println(made, found, size, sum)
}
