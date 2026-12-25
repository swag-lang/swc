package main

import "fmt"

const Rows = 600000

var text []byte
var seed uint32 = 12345
var names = [8]string{"paris", "oslo", "rome", "lisbon", "\"new, york\"", "kyoto", "lima", "cairo"}

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func put(x uint32) {
	var digits [10]byte
	n := 0
	for { digits[n] = '0' + byte(x%10); n++; x /= 10; if x == 0 { break } }
	for n > 0 { n--; text = append(text, digits[n]) }
}
func field(p int) ([]byte, int) {
	if text[p] == '"' {
		p++
		s := p
		for text[p] != '"' { p++ }
		return text[s:p], p + 2
	}
	s := p
	for text[p] != ',' && text[p] != '\n' { p++ }
	return text[s:p], p + 1
}
func whole(f []byte) int64 {
	x, minus := int64(0), f[0] == '-'
	if minus { f = f[1:] }
	for _, c := range f { x = x*10 + int64(c) - '0' }
	if minus { return -x }
	return x
}
func real(f []byte) float64 {
	x, scale, part := 0.0, 1.0, false
	for _, c := range f { if c == '.' { part = true; continue }; x = x*10 + float64(int(c)-'0'); if part { scale *= 10 } }
	return x / scale
}
func main() {
	text = make([]byte, 0, Rows*64)
	for i := uint32(0); i < Rows; i++ {
		put(i); text = append(text, ',')
		text = append(text, names[next()%8]...); text = append(text, ',')
		if next()%4 == 0 { text = append(text, '-') }
		put(next() % 100000); text = append(text, ',')
		put(next() % 1000); text = append(text, '.'); put(10 + next()%90); text = append(text, '\n')
	}
	var total, count [256]int64
	price, ids := 0.0, uint64(0)
	for pass := 0; pass < 8; pass++ {
		for p := 0; p < len(text); {
			var id, name, amount, cost []byte
			id, p = field(p); name, p = field(p); amount, p = field(p); cost, p = field(p)
			h := uint32(0)
			for _, c := range name { h = h*33 + uint32(c) }
			n := whole(amount)
			ids += uint64(whole(id)); total[h&255] += n; count[h&255]++
			price += float64(n) * real(cost)
		}
	}
	sum := ids
	for i := range total { sum = sum*31 + uint64(total[i]^count[i]) }
	fmt.Printf("%d %.0f\n", sum, price)
}
