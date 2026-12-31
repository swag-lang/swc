# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1203 in development, commit `cb844e9242`, not a published release |
| Date | December 31, 2026 |
| Host | Intel Xeon at 2.10 GHz, 4 virtual cores, 15 GB, Linux x86-64, shared cloud machine |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.100.1, Go 1.27.5 |
| Runs | One measurement. Best of 9 for programs, builds alternated, pinned to CPU 2; best of 3 for compile times, measured right after |

`swc` writes code for x86-64-v3, with 32-byte vectors and fused products. The columns marked v3 let gcc and
clang use the same instructions. The other ones are the usual builds, for any x86-64 processor.

## Compile time

The edit-and-rebuild loop is dominated by how long the compiler takes on a project of ordinary size.
This test builds one file of 4,000 independent functions, each a small loop of integer arithmetic,
none of them inlined, then links an executable that calls all of them.

| Compiler | Time |
|---|---:|
| **`swc` release, one function changed** | **0.09 s** |
| **`swc` release** | **0.12 s** |
| **`swc` devmode** | **0.18 s** |
| Go `go build` | 1.22 s |
| rustc `-C opt-level=0` | 1.68 s |
| gcc `-O0` | 2.85 s |
| rustc `-O` | 3.52 s |
| clang `-O2` | 5.67 s |
| gcc `-O2` | 11.72 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.18 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not change. The first
line measures that. All the other builds start without this code.

Small programs build in 10 to 12 ms: the n-body and Mandelbrot kernels below take that with `swc`, where
gcc needs 48 to 63 ms, clang 76 to 88 ms and rustc 96 to 157 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
60 ms the first time, and a script that imports `core` in about 130 ms. `swc` keeps the code of a
script that ran, so the next run takes 3 to 4 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one. The host is
a shared cloud machine: timings on it move by several percent from one run to the next, and by 15 percent or
more for some rows. `fnv`, `bvh` and `adpcm` have moved that much, so one measurement does not settle their
place.

The rows marked (*) measure almost no work and are not significant. The recursion of `fib` is rewritten into a
short computation, which takes about 2 ms. In `cmul`, `imix`, `reduce` and `bytes`, the repeated loops appear to
be removed, which was not verified in the disassembly. The counts of wins and the means below leave these five
rows out unless they say otherwise.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **343** | 386 | 367 | 419 | 444 | 374 | 655 |
| Matrix multiply, 1024x1024 f32 | **99** | 184 | 165 | 180 | 156 | 230 | 416 |
| Matrix multiply, transposed | **291** | 657 | 591 | 610 | 1186 | 638 | 827 |
| Matrix multiply, rows as slices | **103** | 197 | 169 | 198 | 175 | 223 | 408 |
| Sieve of Eratosthenes, 100M | **727** | 837 | 924 | 947 | 944 | 920 | 815 |
| Collatz, 6M starts | **792** | 1182 | 1233 | 851 | 871 | 1105 | 1504 |
| Mandelbrot, 2400x2400 | **134** | 511 | 538 | 488 | 510 | 508 | 470 |
| Recursive Fibonacci (*) | **2** | 353 | 341 | 544 | 599 | 641 | 1049 |
| Spectral norm | **208** | 356 | 447 | 368 | 362 | 421 | 398 |
| saxpy | **64** | 601 | 1091 | 589 | 593 | 586 | 1739 |
| Complex rotation, split arrays (*) | **2** | 85 | 235 | 80 | 74 | 81 | 404 |
| Integer mix over three arrays (*) | **2** | 55 | 42 | 43 | 42 | 45 | 246 |
| Quicksort | **570** | 835 | 885 | 833 | 792 | 906 | 869 |
| FNV-1a hash | 921 | 962 | 1042 | 1059 | 1057 | **792** | 984 |
| Vector structs passed by value | **6** | 10 | 83 | 24 | 21 | 35 | 47 |
| Trial division | 186 | 372 | 371 | **183** | 197 | 231 | 382 |
| Integer reductions (*) | **2** | 149 | 26 | 107 | 34 | 105 | 217 |
| Byte arithmetic (*) | **2** | 16 | 12 | 14 | 14 | 18 | 548 |

| Program | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| `lz` | **298** | 347 | 363 | 303 | 308 | 464 | 356 |
| `json` | 241 | 352 | 256 | **229** | 238 | 292 | 450 |
| `hashmap` | **184** | 265 | 267 | 277 | 265 | 276 | 372 |
| `rays` | **151** | 207 | 158 | 218 | 168 | 193 | 205 |
| `sha256` | 200 | 209 | **195** | 259 | 254 | 261 | 320 |
| `vm` | **376** | 571 | 614 | 535 | 476 | 467 | 674 |
| `paths` | **210** | 320 | 316 | 341 | 341 | 375 | 371 |
| `words` | **356** | 371 | 370 | 368 | 363 | 410 | 441 |
| `blur` | **36** | 286 | 83 | 100 | 85 | 103 | 366 |
| `fft` | **76** | 135 | 131 | 145 | 133 | 131 | 154 |
| `lu` | **110** | 174 | 112 | 127 | 112 | 133 | 175 |
| `edit` | **70** | 354 | 365 | 242 | 207 | 205 | 483 |
| `queens` | **151** | 171 | 168 | 178 | 171 | 165 | 170 |
| `treap` | **275** | 336 | 340 | 369 | 394 | 364 | 367 |
| `life` | **17** | 330 | 262 | 304 | 300 | 413 | 374 |
| `bigint` | **134** | 163 | 143 | 146 | 143 | 135 | 167 |
| `huffman` | **238** | 326 | 291 | 316 | 288 | 291 | 343 |
| `base64` | **224** | 449 | 383 | 416 | 373 | 437 | 644 |
| `sudoku` | **158** | 300 | 182 | 342 | 191 | 290 | 306 |
| `raster` | **131** | 235 | 203 | 240 | 174 | 626 | 292 |
| `kmeans` | **145** | 342 | 242 | 280 | 260 | 284 | 709 |
| `regex` | **173** | 195 | 209 | 220 | 187 | 240 | 339 |
| `noise` | **65** | 114 | 109 | 80 | 80 | 93 | 124 |
| `utf8` | 72 | 79 | 76 | 75 | **69** | 85 | 97 |
| `dct` | **58** | 167 | 88 | 115 | 63 | 96 | 336 |
| `lexer` | 236 | 266 | 290 | 212 | 225 | **208** | 298 |
| `knapsack` | **20** | 50 | 51 | 53 | 53 | 64 | 136 |
| `bvh` | 245 | 241 | 244 | **211** | 245 | 314 | 473 |
| `radix` | **430** | 647 | 556 | 494 | 485 | 653 | 781 |
| `floyd` | **143** | 368 | 159 | 299 | 288 | 280 | 431 |
| `stencil` | **348** | 462 | 384 | 435 | 386 | 415 | 843 |
| `adpcm` | 205 | 273 | 293 | 211 | **180** | 214 | 202 |
| `aes` | 257 | 294 | 278 | 312 | **238** | 250 | 305 |
| `expr` | 171 | 182 | **169** | 201 | 200 | 183 | 190 |
| `crc` | **257** | 273 | 269 | 313 | 336 | 346 | 370 |
| `median` | **23** | 386 | 27 | 41 | 31 | 39 | 399 |
| `btree` | **352** | 526 | 543 | 525 | 530 | 487 | 556 |
| `csv` | **139** | 196 | 165 | 180 | 168 | 180 | 265 |
| `fannkuch` | **150** | 179 | 169 | 166 | 193 | 175 | 164 |
| `trie` | **149** | 179 | 187 | 196 | 173 | 179 | 226 |
| `hull` | **154** | 196 | 177 | 193 | 198 | 177 | 199 |
| `suffix` | **129** | 145 | 146 | 141 | 142 | 141 | 195 |
| `filter` | **83** | 129 | 110 | 155 | 87 | 109 | 143 |
| `poker` | **173** | 364 | 209 | 231 | 213 | 363 | 349 |
| `coder` | 124 | **119** | 142 | 121 | 129 | **119** | 192 |
| `wrap` | 85 | 92 | 91 | 106 | 93 | **81** | 126 |
| `reversi` | **95** | 190 | 129 | 120 | 114 | 137 | 240 |
| `cloth` | 355 | 368 | 331 | **328** | 375 | 440 | 369 |
| `resize` | **46** | 99 | 101 | 90 | 58 | 76 | 110 |
| `skin` | **47** | 66 | 76 | 155 | 102 | 100 | 147 |
| `chacha` | 128 | 234 | 136 | 147 | 129 | **120** | 165 |
| `varint` | **258** | 296 | 277 | 310 | 352 | 308 | 435 |
| `sparse` | **150** | 164 | 151 | 157 | 163 | 163 | 307 |
| `merge` | 366 | 410 | 406 | 436 | 465 | **362** | 417 |
| `label` | **140** | 190 | 146 | 182 | 182 | 157 | 346 |
| `digits` | **187** | 258 | 268 | 220 | 267 | 256 | 324 |
| `yuv` | **71** | 248 | 184 | 218 | 101 | 248 | 366 |

Of the 70 significant rows, Swag is at least 4 percent ahead of the best of the others on 50, within
4 percent of it on 9, and at least 4 percent behind on 11. With the five marked rows, it has the
shortest time on 60 of the 75 rows, and another compiler has it on 15.

`release-safe`, the same programs with runtime safety, takes 1.068 times the time of `release` on the 70
significant rows as a geometric mean, and 1.054 times as a median (1.069 and 1.052 on all 75).

As a geometric mean, Swag takes this part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 13 kernels | 0.52 | 0.42 | 0.52 | 0.50 | 0.48 | 0.35 |
| 57 programs | 0.61 | 0.73 | 0.68 | 0.75 | 0.67 | 0.48 |

### Distance to the best of the others

Each significant row against the fastest of the six other builds, in milliseconds. A negative number means that
Swag takes less time.

At least 4 percent ahead, 50 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `life` | 17 | 262, gcc `-O3` v3 | -94% |
| saxpy | 64 | 586, rustc `-O` | -89% |
| Mandelbrot, 2400x2400 | 134 | 470, Go | -71% |
| `edit` | 70 | 205, rustc `-O` | -66% |
| `knapsack` | 20 | 50, gcc `-O2` | -60% |
| `blur` | 36 | 83, gcc `-O3` v3 | -57% |
| Matrix multiply, transposed | 291 | 591, gcc `-O3` v3 | -51% |
| `fft` | 76 | 131, gcc `-O3` v3 and rustc `-O` | -42% |
| Spectral norm | 208 | 356, gcc `-O2` | -42% |
| `kmeans` | 145 | 242, gcc `-O3` v3 | -40% |
| Vector structs passed by value | 6 | 10, gcc `-O2` | -40% |
| `base64` | 224 | 373, clang `-O3` v3 | -40% |
| Matrix multiply, rows as slices | 103 | 169, gcc `-O3` v3 | -39% |
| Matrix multiply, 1024x1024 f32 | 99 | 156, clang `-O3` v3 | -37% |
| `paths` | 210 | 316, gcc `-O3` v3 | -34% |
| `hashmap` | 184 | 265, gcc `-O2` and clang `-O3` v3 | -31% |
| `yuv` | 71 | 101, clang `-O3` v3 | -30% |
| `skin` | 47 | 66, gcc `-O2` | -29% |
| Quicksort | 570 | 792, clang `-O3` v3 | -28% |
| `btree` | 352 | 487, rustc `-O` | -28% |
| `raster` | 131 | 174, clang `-O3` v3 | -25% |
| `resize` | 46 | 58, clang `-O3` v3 | -21% |
| `vm` | 376 | 467, rustc `-O` | -19% |
| `noise` | 65 | 80, clang `-O2` and clang `-O3` v3 | -19% |
| `treap` | 275 | 336, gcc `-O2` | -18% |
| `huffman` | 238 | 288, clang `-O3` v3 | -17% |
| `poker` | 173 | 209, gcc `-O3` v3 | -17% |
| `reversi` | 95 | 114, clang `-O3` v3 | -17% |
| `csv` | 139 | 165, gcc `-O3` v3 | -16% |
| `digits` | 187 | 220, clang `-O2` | -15% |
| `median` | 23 | 27, gcc `-O3` v3 | -15% |
| `trie` | 149 | 173, clang `-O3` v3 | -14% |
| `sudoku` | 158 | 182, gcc `-O3` v3 | -13% |
| `hull` | 154 | 177, gcc `-O3` v3 and rustc `-O` | -13% |
| `radix` | 430 | 485, clang `-O3` v3 | -11% |
| Sieve of Eratosthenes, 100M | 727 | 815, Go | -11% |
| `floyd` | 143 | 159, gcc `-O3` v3 | -10% |
| `stencil` | 348 | 384, gcc `-O3` v3 | -9% |
| `fannkuch` | 150 | 164, Go | -9% |
| `suffix` | 129 | 141, clang `-O2` and rustc `-O` | -9% |
| `queens` | 151 | 165, rustc `-O` | -8% |
| `dct` | 58 | 63, clang `-O3` v3 | -8% |
| `regex` | 173 | 187, clang `-O3` v3 | -7% |
| Collatz, 6M starts | 792 | 851, clang `-O2` | -7% |
| `varint` | 258 | 277, gcc `-O3` v3 | -7% |
| N-body, 10M steps | 343 | 367, gcc `-O3` v3 | -7% |
| `filter` | 83 | 87, clang `-O3` v3 | -5% |
| `crc` | 257 | 269, gcc `-O3` v3 | -4% |
| `rays` | 151 | 158, gcc `-O3` v3 | -4% |
| `label` | 140 | 146, gcc `-O3` v3 | -4% |

Less than 4 percent apart, 9 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `words` | 356 | 363, clang `-O3` v3 | -2% |
| `lu` | 110 | 112, gcc `-O3` v3 and clang `-O3` v3 | -2% |
| `lz` | 298 | 303, clang `-O2` | -2% |
| `bigint` | 134 | 135, rustc `-O` | -1% |
| `sparse` | 150 | 151, gcc `-O3` v3 | -1% |
| `merge` | 366 | 362, rustc `-O` | +1% |
| `expr` | 171 | 169, gcc `-O3` v3 | +1% |
| Trial division | 186 | 183, clang `-O2` | +2% |
| `sha256` | 200 | 195, gcc `-O3` v3 | +3% |

At least 4 percent behind, 11 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| FNV-1a hash | 921 | 792, rustc `-O` | +16% |
| `bvh` | 245 | 211, clang `-O2` | +16% |
| `adpcm` | 205 | 180, clang `-O3` v3 | +14% |
| `lexer` | 236 | 208, rustc `-O` | +13% |
| `cloth` | 355 | 328, clang `-O2` | +8% |
| `aes` | 257 | 238, clang `-O3` v3 | +8% |
| `chacha` | 128 | 120, rustc `-O` | +7% |
| `json` | 241 | 229, clang `-O2` | +5% |
| `wrap` | 85 | 81, rustc `-O` | +5% |
| `utf8` | 72 | 69, clang `-O3` v3 | +4% |
| `coder` | 124 | 119, gcc `-O2` and rustc `-O` | +4% |

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors it.

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc` computes the result
while it compiles.
