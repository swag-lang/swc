package main

import "fmt"

type Board struct {
	rows, columns, squares [9]uint16
	cells                  [81]uint8
	tries                  int64
}

var puzzles = [4]string{
	"800000000003600000070090200050007000000045700000100030001000068008500010090000400",
	"000000010400000000020000000000050407008000300001090000300400200050100000000806000",
	"000000907000420180000705026100904000050000040000507009920108000034059000507000000",
	"100007090030020008009600500005300900010080002600004000300000010040000007007000300"}

func bits(v uint32) int { n := 0; for v != 0 { v &= v - 1; n++ }; return n }
func lowest(v uint32) int { n := 0; for v&1 == 0 { v >>= 1; n++ }; return n }
func (b *Board) put(at, digit int) {
	bit := uint16(1) << uint(digit)
	r, c := at/9, at%9
	b.rows[r] ^= bit
	b.columns[c] ^= bit
	b.squares[r/3*3+c/3] ^= bit
}
func (b *Board) free(at int) uint32 {
	r, c := at/9, at%9
	return ^uint32(b.rows[r]|b.columns[c]|b.squares[r/3*3+c/3]) & 0x1FF
}
func (b *Board) solve() bool {
	best, least, choices := -1, 10, uint32(0)
	for at := 0; at < 81; at++ {
		if b.cells[at] == 0 {
			f := b.free(at)
			n := bits(f)
			if n < least {
				least, best, choices = n, at, f
				if n < 2 { break }
			}
		}
	}
	if best < 0 { return true }
	for choices != 0 {
		digit := lowest(choices)
		choices &= choices - 1
		b.tries++
		b.cells[best] = uint8(digit + 1)
		b.put(best, digit)
		if b.solve() { return true }
		b.cells[best] = 0
		b.put(best, digit)
	}
	return false
}
func main() {
	tries, solved, sum := int64(0), 0, uint64(0)
	for round := 0; round < 120; round++ {
		for p := 0; p < 4; p++ {
			var b Board
			for i := 0; i < 81; i++ {
				from := i
				if round&1 != 0 { from = 80 - i }
				digit := int(puzzles[p][from] - '0')
				if digit != 0 { digit = (digit+round)%9 + 1 }
				b.cells[i] = uint8(digit)
				if digit != 0 { b.put(i, digit-1) }
			}
			if b.solve() { solved++ }
			tries += b.tries
			for i := 0; i < 81; i++ { sum = sum*31 + uint64(b.cells[i]) }
		}
	}
	fmt.Println(solved, tries, sum)
}
