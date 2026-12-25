package main

import "fmt"

const N = 200000

var text [N]byte
var order, rank, next [N]int32
var counts [N + 256]int32
var seed uint32 = 12345

func dice() uint32 {
	seed = seed*1664525 + 1013904223
	return seed >> 8
}

func build() {
	kinds := int32(256)
	for i := int32(0); i < kinds; i++ {
		counts[i] = 0
	}
	for i := range text {
		rank[i] = int32(text[i])
		counts[text[i]]++
	}
	for i := int32(1); i < kinds; i++ {
		counts[i] += counts[i-1]
	}
	for i := int32(N - 1); i >= 0; i-- {
		counts[rank[i]]--
		order[counts[rank[i]]] = i
	}
	for k := int32(1); k < N; k *= 2 {
		made := 0
		for i := N - k; i < N; i++ {
			next[made] = i
			made++
		}
		for i := range order {
			if order[i] >= k {
				next[made] = order[i] - k
				made++
			}
		}
		for i := int32(0); i < kinds; i++ {
			counts[i] = 0
		}
		for i := range rank {
			counts[rank[i]]++
		}
		for i := int32(1); i < kinds; i++ {
			counts[i] += counts[i-1]
		}
		for i := int32(N - 1); i >= 0; i-- {
			c := rank[next[i]]
			counts[c]--
			order[counts[c]] = next[i]
		}
		next[order[0]] = 0
		last := int32(0)
		for i := 1; i < N; i++ {
			a, b := order[i-1], order[i]
			x, y := int32(-1), int32(-1)
			if a+k < N {
				x = rank[a+k]
			}
			if b+k < N {
				y = rank[b+k]
			}
			if rank[a] != rank[b] || x != y {
				last++
			}
			next[b] = last
		}
		rank = next
		kinds = last + 1
		if kinds == N {
			break
		}
	}
}

func main() {
	sum := uint64(0)
	for round := 0; round < 12; round++ {
		for i := range text {
			if i >= 1000 && dice()%50 != 0 {
				text[i] = text[i-1000+int(dice()%2)]
			} else {
				text[i] = byte('a' + dice()%4)
			}
		}
		build()
		common, size := int64(0), int32(0)
		for i := int32(0); i < N; i++ {
			if rank[i] == 0 {
				size = 0
				continue
			}
			other := order[rank[i]-1]
			for i+size < N && other+size < N && text[i+size] == text[other+size] {
				size++
			}
			common += int64(size)
			if size > 0 {
				size--
			}
		}
		sum = sum*31 + uint64(common) + uint64(order[N/2])
	}
	fmt.Println(sum)
}
