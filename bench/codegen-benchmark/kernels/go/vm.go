package main

import "fmt"

const (
	Set = iota
	Move
	Add
	Mul
	And
	Half
	AddImm
	Load
	Store
	Jump
	IfLess
	IfZero
	Call
	Return
	Stop
)

type Code struct { op, a, b, c uint8; imm int32 }

// Counts the primes under 5,000,000 with a sieve, then sums the steps of `x = x * 3 + 1` and `x = x / 2` by a call.
var program = [...]Code{
  {Set, 0, 0, 0, 0}, {Set, 1, 0, 0, 5000000}, {Set, 2, 0, 0, 2}, {Set, 3, 0, 0, 1},
  {Load, 4, 2, 0, 0}, {IfZero, 4, 0, 0, 7}, {Jump, 0, 0, 0, 12}, {AddImm, 0, 0, 0, 1},
  {Add, 5, 2, 2, 0}, {IfLess, 5, 1, 0, 11}, {Jump, 0, 0, 0, 12}, {Jump, 0, 0, 0, 15},
  {AddImm, 2, 2, 0, 1}, {IfLess, 2, 1, 0, 4}, {Jump, 0, 0, 0, 18}, {Store, 3, 5, 0, 0},
  {Add, 5, 5, 2, 0}, {Jump, 0, 0, 0, 9}, {Set, 6, 0, 0, 1}, {Set, 7, 0, 0, 300000},
  {Set, 8, 0, 0, 0}, {Set, 12, 0, 0, 1}, {Move, 9, 6, 0, 0}, {Call, 0, 0, 0, 28},
  {Add, 8, 8, 10, 0}, {AddImm, 6, 6, 0, 1}, {IfLess, 6, 7, 0, 22}, {Stop, 0, 0, 0, 0},
  {Set, 10, 0, 0, 0}, {Set, 13, 0, 0, 1}, {Set, 14, 0, 0, 3}, {IfLess, 13, 9, 0, 33},
  {Return, 0, 0, 0, 0}, {AddImm, 10, 10, 0, 1}, {And, 11, 9, 12, 0}, {IfZero, 11, 0, 0, 39},
  {Mul, 9, 9, 14, 0}, {AddImm, 9, 9, 0, 1}, {Jump, 0, 0, 0, 31}, {Half, 9, 9, 0, 0},
  {Jump, 0, 0, 0, 31},
}
var memory [5000001]int64
var r [16]int64

func run() uint64 {
	pc, link := 0, 0
	count := uint64(0)
	for {
		i := &program[pc]
		pc++
		count++
		switch i.op {
		case Set: r[i.a] = int64(i.imm)
		case Move: r[i.a] = r[i.b]
		case Add: r[i.a] = r[i.b] + r[i.c]
		case Mul: r[i.a] = r[i.b] * r[i.c]
		case And: r[i.a] = r[i.b] & r[i.c]
		case Half: r[i.a] = r[i.b] >> 1
		case AddImm: r[i.a] = r[i.b] + int64(i.imm)
		case Load: r[i.a] = memory[r[i.b]+int64(i.imm)]
		case Store: memory[r[i.b]+int64(i.imm)] = r[i.a]
		case Jump: pc = int(i.imm)
		case IfLess: if r[i.a] < r[i.b] { pc = int(i.imm) }
		case IfZero: if r[i.a] == 0 { pc = int(i.imm) }
		case Call: link = pc; pc = int(i.imm)
		case Return: pc = link
		case Stop: return count
		}
	}
}
func main() { count := run(); fmt.Println(r[0], r[8], count) }
