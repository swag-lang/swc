package main

import "fmt"

const (
	Number = iota
	X
	Y
	Add
	Sub
	Mul
	Less
	If
	Negate
)

type Node struct {
	kind    int32
	value   int64
	a, b, c *Node
}

var made int
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func tree(depth int) *Node {
	made++
	pick := next() % 16
	if depth == 0 {
		value := int64(next()%100) - 50
		if pick < 6 { return &Node{kind: X} }
		if pick < 11 { return &Node{kind: Y} }
		return &Node{kind: Number, value: value}
	}
	kinds := [16]int32{Add, Add, Add, Add, Add, Sub, Sub, Sub, Mul, Mul, Mul, If, If, Negate, Less, Less}
	n := &Node{kind: kinds[pick]}
	n.a = tree(depth - 1)
	if n.kind != Negate { n.b = tree(depth - 1) }
	if n.kind == If { n.c = tree(depth - 1) }
	return n
}
func eval(n *Node, x, y int64) int64 {
	switch n.kind {
	case Number: return n.value
	case X: return x
	case Y: return y
	case Add: return eval(n.a, x, y) + eval(n.b, x, y)
	case Sub: return eval(n.a, x, y) - eval(n.b, x, y)
	case Mul: return (eval(n.a, x, y) * eval(n.b, x, y)) % 1000003
	case Less: if eval(n.a, x, y) < eval(n.b, x, y) { return 1 }; return 0
	case If: if eval(n.a, x, y) > 0 { return eval(n.b, x, y) }; return eval(n.c, x, y)
	case Negate: return -eval(n.a, x, y)
	}
	return 0
}
func main() {
	root := tree(7)
	sum := uint64(0)
	for y := int64(0); y < 600; y++ { for x := int64(0); x < 600; x++ { sum = sum*31 + uint64(eval(root, x-300, y-300)) } }
	fmt.Println(made, sum)
}
