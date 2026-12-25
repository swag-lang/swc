package main

import "fmt"

const N = 10

func main() {
	var perm1, count, perm [N]int32
	most, r, sum, index := int32(0), int32(N), int64(0), int64(0)
	for i := range perm1 {
		perm1[i] = int32(i)
	}
	for {
		for r != 1 {
			count[r-1] = r
			r--
		}
		perm = perm1
		flips := int32(0)
		for k := perm[0]; k != 0; k = perm[0] {
			for i, j := int32(0), k; i < j; i, j = i+1, j-1 {
				perm[i], perm[j] = perm[j], perm[i]
			}
			flips++
		}
		if flips > most {
			most = flips
		}
		if index%2 == 0 {
			sum += int64(flips)
		} else {
			sum -= int64(flips)
		}
		for {
			if r == N {
				fmt.Println(sum, most)
				return
			}
			first := perm1[0]
			for i := int32(0); i < r; i++ {
				perm1[i] = perm1[i+1]
			}
			perm1[r] = first
			count[r]--
			if count[r] > 0 {
				break
			}
			r++
		}
		index++
	}
}
