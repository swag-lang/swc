# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1203 in development, commit `6711aa4254`, not a published release |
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
| **`swc` release, one function changed** | **0.08 s** |
| **`swc` release** | **0.11 s** |
| **`swc` devmode** | **0.15 s** |
| Go `go build` | 1.13 s |
| rustc `-C opt-level=0` | 1.91 s |
| gcc `-O0` | 2.27 s |
| rustc `-O` | 3.38 s |
| clang `-O2` | 5.82 s |
| gcc `-O2` | 13.26 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.17 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not change. The first
line measures that. All the other builds start without this code.

Small programs build in 11 to 13 ms: the n-body and Mandelbrot kernels below take that with `swc`, where
gcc needs 45 to 70 ms, clang 74 to 104 ms and rustc 82 to 136 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
60 ms the first time, and a script that imports `core` in about 120 ms. `swc` keeps the code of a
script that ran, so the next run takes 3 to 4 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one. The host is
a shared cloud machine: timings on it move by several percent from one run to the next, and by 15 percent or
more for some rows.

Each turn of a repeated loop depends on the turns before it, and each call of `fib` has its own arguments, so
that no compiler can skip the work or reuse a result.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **312** | 445 | 398 | 433 | 367 | 373 | 734 |
| Matrix multiply, 1024x1024 f32 | **98** | 202 | 149 | 186 | 158 | 217 | 480 |
| Matrix multiply, transposed | **314** | 617 | 660 | 662 | 1177 | 674 | 845 |
| Matrix multiply, rows as slices | **119** | 229 | 182 | 201 | 176 | 226 | 452 |
| Sieve of Eratosthenes, 100M | **627** | 691 | 669 | 767 | 720 | 724 | 760 |
| Collatz, 6M starts | **726** | 1337 | 1298 | 1036 | 934 | 957 | 1401 |
| Mandelbrot, 2400x2400 | **162** | 542 | 582 | 519 | 515 | 494 | 527 |
| Recursive Fibonacci | **473** | 482 | 546 | 778 | 682 | 608 | 1060 |
| Spectral norm | **198** | 380 | 404 | 405 | 358 | 356 | 373 |
| saxpy | **59** | 572 | 1038 | 599 | 586 | 583 | 1794 |
| Complex rotation, split arrays | **64** | 102 | 224 | 77 | 85 | 94 | 409 |
| Integer mix over three arrays | **41** | 62 | 61 | 72 | 67 | 62 | 323 |
| Quicksort | **679** | 796 | 766 | 803 | 891 | 975 | 901 |
| FNV-1a hash | **757** | 861 | 863 | 920 | 937 | 771 | 950 |
| Vector structs passed by value | **8** | 11 | 88 | 21 | 21 | 35 | 40 |
| Trial division | 220 | 326 | 298 | 225 | 225 | **184** | 357 |
| Integer reductions | **28** | 143 | 36 | 116 | 36 | 117 | 247 |
| Byte arithmetic | **13** | 20 | 18 | 20 | 18 | 26 | 486 |

| Program | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| `lz` | **259** | 375 | 367 | 358 | 357 | 384 | 360 |
| `json` | 237 | 320 | 260 | **232** | 235 | 267 | 457 |
| `hashmap` | **190** | 253 | 254 | 265 | 267 | 265 | 342 |
| `rays` | **145** | 177 | 169 | 207 | 196 | 189 | 188 |
| `sha256` | 218 | 209 | **193** | 226 | 210 | 205 | 255 |
| `vm` | **345** | 593 | 579 | 534 | 501 | 486 | 632 |
| `paths` | **198** | 313 | 312 | 305 | 321 | 329 | 386 |
| `words` | **346** | 374 | 361 | 361 | 373 | 401 | 455 |
| `blur` | **36** | 293 | 86 | 121 | 102 | 103 | 380 |
| `fft` | **86** | 135 | 136 | 136 | 140 | 135 | 142 |
| `lu` | 115 | 189 | **113** | 131 | 116 | 135 | 181 |
| `edit` | **72** | 395 | 338 | 242 | 206 | 231 | 555 |
| `queens` | **143** | 187 | 158 | 157 | 150 | 167 | 190 |
| `treap` | **252** | 321 | 306 | 356 | 370 | 365 | 372 |
| `life` | **19** | 317 | 237 | 304 | 311 | 482 | 374 |
| `bigint` | **116** | 143 | 145 | 153 | 171 | 155 | 177 |
| `huffman` | **246** | 296 | 289 | 283 | 288 | 327 | 326 |
| `base64` | **218** | 454 | 404 | 406 | 387 | 437 | 619 |
| `sudoku` | 178 | 279 | **164** | 273 | 189 | 284 | 296 |
| `raster` | **121** | 251 | 221 | 210 | 165 | 628 | 276 |
| `kmeans` | **154** | 347 | 290 | 273 | 232 | 329 | 640 |
| `regex` | **180** | 190 | 212 | 188 | 181 | 269 | 318 |
| `noise` | **60** | 128 | 100 | 80 | 66 | 99 | 134 |
| `utf8` | 72 | 80 | 75 | 73 | **66** | 81 | 93 |
| `dct` | **48** | 165 | 82 | 118 | 51 | 90 | 272 |
| `lexer` | 220 | 231 | 245 | 215 | 217 | **207** | 272 |
| `knapsack` | **16** | 56 | 57 | 54 | 53 | 50 | 128 |
| `bvh` | 214 | 272 | 299 | 242 | **211** | 250 | 461 |
| `radix` | **380** | 594 | 537 | 459 | 453 | 631 | 731 |
| `floyd` | **146** | 415 | 166 | 294 | 285 | 293 | 384 |
| `stencil` | **337** | 475 | 385 | 419 | 377 | 418 | 836 |
| `adpcm` | **178** | 274 | 262 | 180 | 205 | 181 | 231 |
| `aes` | **216** | 280 | 224 | 264 | 239 | 259 | 254 |
| `expr` | **151** | 165 | 164 | 175 | 194 | 199 | **151** |
| `crc` | **241** | 266 | 261 | 300 | 314 | 301 | 354 |
| `median` | **22** | 365 | 27 | 36 | 27 | 39 | 426 |
| `btree` | **366** | 531 | 566 | 533 | 568 | 494 | 537 |
| `csv` | **162** | 242 | 199 | 211 | 171 | 176 | 232 |
| `fannkuch` | 156 | 173 | **150** | 162 | 193 | 153 | 162 |
| `trie` | **132** | 165 | 153 | 156 | 162 | 154 | 196 |
| `hull` | **139** | 188 | 180 | 157 | 209 | 205 | 240 |
| `suffix` | **134** | 141 | 150 | 137 | 139 | 147 | 230 |
| `filter` | **78** | 135 | 112 | 127 | 83 | 108 | 164 |
| `poker` | 175 | 340 | 174 | 201 | **173** | 299 | 378 |
| `coder` | **104** | 120 | 123 | 112 | 108 | 133 | 199 |
| `wrap` | 85 | 100 | 89 | 95 | **79** | **79** | 105 |
| `reversi` | **104** | 194 | 137 | 140 | 130 | 133 | 214 |
| `cloth` | 325 | 359 | 342 | **315** | 346 | 381 | 322 |
| `resize` | **39** | 100 | 92 | 101 | 63 | 90 | 108 |
| `skin` | **56** | 64 | 74 | 139 | 106 | 88 | 127 |
| `chacha` | **114** | 255 | 132 | 131 | 117 | 145 | 175 |
| `varint` | **247** | 366 | 339 | 325 | 360 | 360 | 465 |
| `sparse` | 158 | 170 | 162 | **154** | 173 | 168 | 304 |
| `merge` | **319** | 365 | 384 | 501 | 436 | 367 | 391 |
| `label` | **112** | 174 | 165 | 145 | 172 | 142 | 308 |
| `digits` | **168** | 261 | 236 | 256 | 215 | 252 | 254 |
| `yuv` | **82** | 205 | 180 | 246 | 117 | 208 | 301 |

Of the 75 rows, Swag is at least 4 percent ahead of the best of the others on 53, less than 4 percent
from it on 15, and at least 4 percent behind on 7. It has the shortest time alone on 61 rows and shares
it on one, and another compiler has it on 13.

`release-safe`, the same programs with runtime safety, takes 1.082 times the time of `release` on the 75
rows as a geometric mean, and 1.041 times as a median.

As a geometric mean, Swag takes this part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.54 | 0.49 | 0.53 | 0.57 | 0.52 | 0.26 |
| 57 programs | 0.58 | 0.71 | 0.68 | 0.74 | 0.65 | 0.48 |

### Distance to the best of the others

Each row against the fastest of the six other builds, in milliseconds. A negative number means that
Swag takes less time.

At least 4 percent ahead, 53 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `life` | 19 | 237, gcc `-O3` v3 | -92% |
| saxpy | 59 | 572, gcc `-O2` | -90% |
| `knapsack` | 16 | 50, rustc `-O` | -68% |
| Mandelbrot, 2400x2400 | 162 | 494, rustc `-O` | -67% |
| `edit` | 72 | 206, clang `-O3` v3 | -65% |
| `blur` | 36 | 86, gcc `-O3` v3 | -58% |
| Matrix multiply, transposed | 314 | 617, gcc `-O2` | -49% |
| Spectral norm | 198 | 356, rustc `-O` | -44% |
| `base64` | 218 | 387, clang `-O3` v3 | -44% |
| `resize` | 39 | 63, clang `-O3` v3 | -38% |
| `fft` | 86 | 135, gcc `-O2` and rustc `-O` | -36% |
| `paths` | 198 | 305, clang `-O2` | -35% |
| Matrix multiply, 1024x1024 f32 | 98 | 149, gcc `-O3` v3 | -34% |
| `kmeans` | 154 | 232, clang `-O3` v3 | -34% |
| Integer mix over three arrays | 41 | 61, gcc `-O3` v3 | -33% |
| Matrix multiply, rows as slices | 119 | 176, clang `-O3` v3 | -32% |
| `yuv` | 82 | 117, clang `-O3` v3 | -30% |
| `vm` | 345 | 486, rustc `-O` | -29% |
| Byte arithmetic | 13 | 18, gcc `-O3` v3 and clang `-O3` v3 | -28% |
| `lz` | 259 | 357, clang `-O3` v3 | -27% |
| Vector structs passed by value | 8 | 11, gcc `-O2` | -27% |
| `raster` | 121 | 165, clang `-O3` v3 | -27% |
| `btree` | 366 | 494, rustc `-O` | -26% |
| `hashmap` | 190 | 253, gcc `-O2` | -25% |
| `varint` | 247 | 325, clang `-O2` | -24% |
| Collatz, 6M starts | 726 | 934, clang `-O3` v3 | -22% |
| Integer reductions | 28 | 36, gcc `-O3` v3 and clang `-O3` v3 | -22% |
| `digits` | 168 | 215, clang `-O3` v3 | -22% |
| `label` | 112 | 142, rustc `-O` | -21% |
| `reversi` | 104 | 130, clang `-O3` v3 | -20% |
| `bigint` | 116 | 143, gcc `-O2` | -19% |
| `median` | 22 | 27, gcc `-O3` v3 and clang `-O3` v3 | -19% |
| `treap` | 252 | 306, gcc `-O3` v3 | -18% |
| Complex rotation, split arrays | 64 | 77, clang `-O2` | -17% |
| `radix` | 380 | 453, clang `-O3` v3 | -16% |
| N-body, 10M steps | 312 | 367, clang `-O3` v3 | -15% |
| `rays` | 145 | 169, gcc `-O3` v3 | -14% |
| `trie` | 132 | 153, gcc `-O3` v3 | -14% |
| `huffman` | 246 | 283, clang `-O2` | -13% |
| `merge` | 319 | 365, gcc `-O2` | -13% |
| `skin` | 56 | 64, gcc `-O2` | -12% |
| `floyd` | 146 | 166, gcc `-O3` v3 | -12% |
| `hull` | 139 | 157, clang `-O2` | -11% |
| Quicksort | 679 | 766, gcc `-O3` v3 | -11% |
| `stencil` | 337 | 377, clang `-O3` v3 | -11% |
| `noise` | 60 | 66, clang `-O3` v3 | -9% |
| `crc` | 241 | 261, gcc `-O3` v3 | -8% |
| Sieve of Eratosthenes, 100M | 627 | 669, gcc `-O3` v3 | -6% |
| `filter` | 78 | 83, clang `-O3` v3 | -6% |
| `dct` | 48 | 51, clang `-O3` v3 | -6% |
| `csv` | 162 | 171, clang `-O3` v3 | -5% |
| `queens` | 143 | 150, clang `-O3` v3 | -5% |
| `words` | 346 | 361, gcc `-O3` v3 and clang `-O2` | -4% |

Less than 4 percent apart, 15 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `coder` | 104 | 108, clang `-O3` v3 | -4% |
| `aes` | 216 | 224, gcc `-O3` v3 | -4% |
| `chacha` | 114 | 117, clang `-O3` v3 | -3% |
| `suffix` | 134 | 137, clang `-O2` | -2% |
| Recursive Fibonacci | 473 | 482, gcc `-O2` | -2% |
| FNV-1a hash | 757 | 771, rustc `-O` | -2% |
| `adpcm` | 178 | 180, clang `-O2` | -1% |
| `regex` | 180 | 181, clang `-O3` v3 | -1% |
| `expr` | 151 | 151, Go | 0% |
| `poker` | 175 | 173, clang `-O3` v3 | +1% |
| `bvh` | 214 | 211, clang `-O3` v3 | +1% |
| `lu` | 115 | 113, gcc `-O3` v3 | +2% |
| `json` | 237 | 232, clang `-O2` | +2% |
| `sparse` | 158 | 154, clang `-O2` | +3% |
| `cloth` | 325 | 315, clang `-O2` | +3% |

At least 4 percent behind, 7 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| Trial division | 220 | 184, rustc `-O` | +20% |
| `sha256` | 218 | 193, gcc `-O3` v3 | +13% |
| `utf8` | 72 | 66, clang `-O3` v3 | +9% |
| `sudoku` | 178 | 164, gcc `-O3` v3 | +9% |
| `wrap` | 85 | 79, clang `-O3` v3 and rustc `-O` | +8% |
| `lexer` | 220 | 207, rustc `-O` | +6% |
| `fannkuch` | 156 | 150, gcc `-O3` v3 | +4% |

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors it.
Several optimizations of `swc` currently apply to only one program of this benchmark,
so a lead on such a program should be read with caution: `edit`, `btree`, `bigint`, `base64` and `kmeans`. For
each of them, one independent variant of the program did not trigger them.
