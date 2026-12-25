package main

import "fmt"

const N = 24000000
const NAMES = 16384
const (
	NAME = iota
	KEYWORD
	NUMBER
	TEXT
	SIGN
)

type Token struct{ kind, first, size int32 }
type Name struct {
	hash               uint32
	first, size, count int32
}

var source [N + 64]uint8
var tokens [N / 2]Token
var names [NAMES]Name
var keywords = [12]string{"if", "else", "while", "for", "return", "func", "var", "let", "struct", "enum", "break", "continue"}

const signs = "+-*/=<>(){}[];,."

var seed uint32 = 12345

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func put(at int, s string) int { return at + copy(source[at:], s) }
func write() {
	at := 0
	for at < N-64 {
		kind := next() % 16
		if kind < 6 {
			name := next() % 3000
			source[at] = uint8('a' + name%26)
			at++
			for i := uint32(0); i < 2+name%7; i++ { source[at] = uint8('a' + (name*(i+3)>>2)%26); at++ }
			if name&3 == 0 { source[at] = '_'; source[at+1] = uint8('0' + name%10); at += 2 }
		} else if kind < 8 { at = put(at, keywords[next()%12]) } else if kind < 10 {
			digits := 1 + next()%6
			for i := uint32(0); i < digits; i++ { source[at] = uint8('0' + next()%10); at++ }
		} else if kind == 10 {
			source[at] = '"'
			at++
			for i := next() % 12; i > 0; i-- { if i == 5 { at = put(at, "\\\"") } else { at = put(at, "x") } }
			source[at] = '"'
			at++
		} else if kind == 11 && next()%4 == 0 { at = put(at, "// a comment, until the end\n") } else { source[at] = signs[next()%16]; at++ }
		if next()%3 != 0 || kind < 10 { if next()%8 == 0 { source[at] = '\n' } else { source[at] = ' ' }; at++ }
	}
	source[at] = 0
}
func isLetter(c uint8) bool { return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_' }
func isDigit(c uint8) bool { return c >= '0' && c <= '9' }
func isKeyword(s []uint8) bool {
	for _, k := range keywords { if string(s) == k { return true } }
	return false
}
func count(hash uint32, first, size int) {
	at := hash % NAMES
	for names[at].size != 0 {
		n := &names[at]
		if n.hash == hash && int(n.size) == size && string(source[n.first:int(n.first)+size]) == string(source[first:first+size]) { n.count++; return }
		at = (at + 1) % NAMES
	}
	names[at] = Name{hash, int32(first), int32(size), 1}
}
func main() {
	write()
	made, lines, at, numbers := 0, 0, 0, uint64(0)
	for {
		c := source[at]
		if c == 0 { break }
		if c == ' ' { at++; continue }
		if c == '\n' { lines++; at++; continue }
		first, kind := at, int32(SIGN)
		if isLetter(c) {
			hash := uint32(2166136261)
			for isLetter(source[at]) || isDigit(source[at]) { hash = (hash ^ uint32(source[at])) * 16777619; at++ }
			if isKeyword(source[first:at]) { kind = KEYWORD } else { kind = NAME; count(hash, first, at-first) }
		} else if isDigit(c) {
			v := uint64(0)
			for isDigit(source[at]) { v = v*10 + uint64(source[at]-'0'); at++ }
			numbers += v
			kind = NUMBER
		} else if c == '"' {
			at++
			for source[at] != '"' { if source[at] == '\\' { at += 2 } else { at++ } }
			at++
			kind = TEXT
		} else if c == '/' && source[at+1] == '/' {
			for source[at] != 0 && source[at] != '\n' { at++ }
			continue
		} else { at++ }
		tokens[made] = Token{kind, int32(first), int32(at - first)}
		made++
	}
	var kinds [5]int64
	sum, distinct := uint64(0), 0
	for i := 0; i < made; i++ { kinds[tokens[i].kind]++; sum = sum*31 + uint64(tokens[i].first+tokens[i].size) }
	for i := range names { if names[i].size != 0 { distinct++; sum += uint64(names[i].count) * uint64(names[i].hash) } }
	fmt.Println(lines, kinds[0], kinds[1], kinds[2], kinds[3], kinds[4], distinct, numbers, sum)
}
