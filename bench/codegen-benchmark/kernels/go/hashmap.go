package main

import "fmt"

const Slots = 1 << 20

type Entry struct{ key, value uint64 }

var entries [Slots]Entry
var used int
var state uint64 = 88172645463325252

func next() uint64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
func home(key uint64) int { return int(key * 0x9E3779B97F4A7C15 >> 44) }

// Zero is not a key.
func find(key uint64) int { i := home(key); for entries[i].key != 0 && entries[i].key != key { i = (i + 1) & (Slots - 1) }; return i }
func add(key, value uint64) { e := &entries[find(key)]; if e.key == 0 { e.key = key; e.value = 0; used++ }; e.value += value }
func erase(key uint64) bool {
	i := find(key)
	if entries[i].key == 0 { return false }
	hole := i
	for {
		i = (i + 1) & (Slots - 1)
		if entries[i].key == 0 { break }
		h := home(entries[i].key)
		if (i-h)&(Slots-1) >= (i-hole)&(Slots-1) { entries[hole] = entries[i]; hole = i }
	}
	entries[hole].key = 0
	used--
	return true
}
func main() {
	sum, hits, gone := uint64(0), 0, 0
	for i := uint64(0); i < 12000000; i++ {
		r := next()
		key, what := (r>>20)%1000000+1, r&7
		if what < 3 { add(key, r&255) } else if what < 7 { e := &entries[find(key)]; if e.key != 0 { hits++; sum += e.value * i } } else if erase(key) { gone++ }
	}
	fmt.Println(used, hits, gone, sum)
}
