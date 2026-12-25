package main

import "fmt"

const N = 4000000
const letters = "etaoin shrdlu.,\n0123456789@ab"

var text [N + 1]uint8
var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }

type Item struct {
	at   []uint8
	size int
}

func itemOf(p []uint8) Item { size := 1; if p[0] == '[' { for p[size-1] != ']' { size++ } }; return Item{p, size} }
func accepts(it Item, c uint8) bool {
	if c == 0 { return false }
	if it.at[0] == '.' { return c != '\n' }
	if it.at[0] != '[' { return it.at[0] == c }
	for i := 1; i < it.size-1; i++ {
		if it.at[i+1] == '-' && i+2 < it.size-1 {
			if c >= it.at[i] && c <= it.at[i+2] { return true }
			i += 2
		} else if it.at[i] == c { return true }
	}
	return false
}
func find(p, s []uint8) int64 {
	if p[0] == 0 { return 0 }
	it := itemOf(p)
	many := p[it.size]
	if many == '*' || many == '+' || many == '?' {
		most, least, limit := int64(0), int64(0), int64(1000)
		if many == '+' { least = 1 }
		if many == '?' { limit = 1 }
		for most < limit && accepts(it, s[most]) { most++ }
		for ; most >= least; most-- { if rest := find(p[it.size+1:], s[most:]); rest >= 0 { return most + rest } }
		return -1
	}
	if !accepts(it, s[0]) { return -1 }
	rest := find(p[it.size:], s[1:])
	if rest < 0 { return -1 }
	return rest + 1
}
func main() {
	for i := 0; i < N; i++ { text[i] = letters[next()%uint32(len(letters))] }
	sum, found := uint64(0), 0
	for _, p := range []string{"[a-z]+@[a-z]+\x00", "th?e\x00", "[0-9]+\\.[0-9]*\x00", "a.*b\x00", "s[aeiou]+n?t\x00", "[0-9][0-9][0-9]+ [a-z]\x00"} {
		pattern := []uint8(p)
		for i := 0; i < N; {
			size := find(pattern, text[i:])
			if size > 0 { found++; sum = sum*31 + uint64(int64(i)^size); i += int(size) } else { i++ }
		}
	}
	fmt.Println(found, sum)
}
