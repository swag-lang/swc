package main

import ("fmt"; "strconv")

var doc []byte
var at int
var seed uint32 = 12345
var total int64
var hash uint32 = 2166136261
var counts [6]int64
var tens = [16]float64{1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15}

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func put(s string) { doc = append(doc, s...) }
func putNumber(v uint32) { doc = strconv.AppendUint(doc, uint64(v), 10) }
func putWord() { n := 3 + next()%9; put("\""); for ; n > 0; n-- { if next()%40 == 0 { put("\\n") } else { doc = append(doc, 'a'+byte(next()%26)) } }; put("\"") }
func writeDoc() {
	put("[")
	for i := uint32(0); i < 200000; i++ {
		if i != 0 { put(",\n") }
		put("  {\"id\": "); putNumber(i); put(", \"name\": "); putWord(); put(", \"tags\": [")
		n := next() % 4
		for k := uint32(0); k < n; k++ { if k != 0 { put(", ") }; putWord() }
		put("], \"place\": [-"); putNumber(next() % 1000); put("."); putNumber(100 + next()%900); put(", "); putNumber(next() % 100); put(".5e2], \"on\": ")
		if next()%2 != 0 { put("true") } else { put("false") }
		put(", \"next\": null}")
	}
	put("]\n")
}
func blank() { for doc[at] == ' ' || doc[at] == '\n' || doc[at] == '\t' || doc[at] == '\r' { at++ } }
func take() byte { at++; return doc[at-1] }
func digit() bool { return doc[at] >= '0' && doc[at] <= '9' }
func expect(s string) bool { for i := 0; i < len(s); i++ { if take() != s[i] { return false } }; return true }
func text() bool {
	at++
	for {
		c := take()
		if c == '"' { return true }
		if c < ' ' { return false }
		if c == '\\' { c = take(); switch c { case 'n': c = '\n'; case 't': c = '\t'; case '"', '\\': default: return false } }
		hash = (hash ^ uint32(c)) * 16777619
	}
}
func number() bool {
	minus := doc[at] == '-'
	if minus { at++ }
	if !digit() { return false }
	v, scale := uint64(0), 0
	for digit() { v = v*10 + uint64(take()-'0') }
	if doc[at] == '.' { at++; for digit() { v = v*10 + uint64(take()-'0'); scale-- } }
	if doc[at] == 'e' {
		at++
		less, e := doc[at] == '-', 0
		if less { at++ }
		for digit() { e = e*10 + int(take()-'0') }
		if less { scale -= e } else { scale += e }
	}
	if scale < -15 || scale > 15 { return false }
	d := float64(int64(v))
	if scale < 0 { d /= tens[-scale] } else { d *= tens[scale] }
	if minus { d = -d }
	total += int64(d * 100)
	return true
}
func object(depth int) bool {
	at++
	blank()
	if doc[at] == '}' { at++; return true }
	for {
		blank()
		if doc[at] != '"' || !text() { return false }
		blank()
		if take() != ':' || !value(depth+1) { return false }
		blank()
		c := take()
		if c == '}' { return true }
		if c != ',' { return false }
	}
}
func array(depth int) bool {
	at++
	blank()
	if doc[at] == ']' { at++; return true }
	for {
		if !value(depth + 1) { return false }
		blank()
		c := take()
		if c == ']' { return true }
		if c != ',' { return false }
	}
}
func value(depth int) bool {
	if depth > 64 { return false }
	blank()
	switch doc[at] {
	case '{': counts[0]++; return object(depth)
	case '[': counts[1]++; return array(depth)
	case '"': counts[2]++; return text()
	case 't': counts[3]++; return expect("true")
	case 'f': counts[3]++; return expect("false")
	case 'n': counts[4]++; return expect("null")
	default: counts[5]++; return number()
	}
}
func main() {
	writeDoc()
	ok := 1
	for r := 0; r < 8; r++ { at = 0; if !value(0) { ok = 0 } }
	fmt.Println(len(doc), total, hash, counts[0], counts[1], counts[2], counts[3], counts[4], counts[5], ok)
}
