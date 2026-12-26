package main

import "fmt"

const N = 3000000
const Words = "the quick brown fox jumps over a lazy dog and then runs to the river, where it drinks. "

var text, back [N]byte
var packed [N * 2]byte
var odds [256][256]uint16
var seed uint32 = 12345

type Encoder struct {
	low         uint64
	span, left  uint32
	held        byte
	at          int
}
type Decoder struct {
	span, code uint32
	at         int
}

func next() uint32 { seed = seed*1664525 + 1013904223; return seed >> 8 }
func reset() { for i := range odds { for j := range odds[i] { odds[i][j] = 1024 } } }
func (e *Encoder) shift() {
	if uint32(e.low) < 0xFF000000 || e.low>>32 != 0 {
		carry, held := byte(e.low>>32), e.held
		for {
			packed[e.at] = held + carry
			e.at++
			held = 0xFF
			e.left--
			if e.left == 0 { break }
		}
		e.held = byte(e.low >> 24)
	}
	e.left++
	e.low = (e.low & 0x00FFFFFF) << 8
}
func (e *Encoder) put(odd *uint16, bit uint32) {
	bound := (e.span >> 11) * uint32(*odd)
	if bit == 0 { e.span = bound; *odd += (2048 - *odd) >> 5 } else { e.low += uint64(bound); e.span -= bound; *odd -= *odd >> 5 }
	for e.span < 1<<24 { e.span <<= 8; e.shift() }
}
func (d *Decoder) get(odd *uint16) uint32 {
	bound, bit := (d.span>>11)*uint32(*odd), uint32(0)
	if d.code < bound { d.span = bound; *odd += (2048 - *odd) >> 5 } else { d.code -= bound; d.span -= bound; *odd -= *odd >> 5; bit = 1 }
	for d.span < 1<<24 { d.span <<= 8; d.code = d.code<<8 | uint32(packed[d.at]); d.at++ }
	return bit
}
func main() {
	from := uint32(0)
	for i := range text {
		if next()%9 == 0 { from = next() % 87 }
		text[i] = Words[from]
		if from == 86 { from = 0 } else { from++ }
	}
	e := Encoder{0, 0xFFFFFFFF, 1, 0, 0}
	reset()
	last := byte(0)
	for _, c := range text {
		node := uint32(1)
		for k := 7; k >= 0; k-- { bit := uint32(c) >> k & 1; e.put(&odds[last][node], bit); node = node*2 + bit }
		last = c
	}
	for i := 0; i < 5; i++ { e.shift() }
	d := Decoder{0xFFFFFFFF, 0, 1}
	for i := 0; i < 4; i++ { d.code = d.code<<8 | uint32(packed[d.at]); d.at++ }
	reset()
	last = 0
	for i := range back {
		node := uint32(1)
		for node < 256 { node = node*2 + d.get(&odds[last][node]) }
		last = byte(node)
		back[i] = last
	}
	wrong, sum := 0, uint64(0)
	for i := range back { if back[i] != text[i] { wrong++ } }
	for i := 0; i < e.at; i++ { sum = sum*31 + uint64(packed[i]) }
	fmt.Println(e.at, wrong, sum)
}
