# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1202 in development, commit `ef3caa12d`, not a published release |
| Date | December 2026 |
| Host | Intel Xeon at 2.3 GHz, 4 virtual cores, 15 GB, Linux x86-64 |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.97.0, Go 1.27.5 |
| Runs | Best of 3 for compile times, best of two passes of 5 for programs, one process at a time |

`swc` writes code for x86-64-v3, with 32-byte vectors and fused products. The columns marked v3 let gcc and
clang use the same instructions. The other ones are the usual builds, for any x86-64 processor.

The host is not the one of the report on 0.1.1200, so only the ratios of the two compare.

## Compile time

The edit-and-rebuild loop is dominated by how long the compiler takes on a project of ordinary size.
This test builds one file of 4,000 independent functions, each a small loop of integer arithmetic,
none of them inlined, then links an executable that calls all of them.

| Compiler | Time |
|---|---:|
| **`swc` release, one function changed** | **0.07 s** |
| **`swc` release** | **0.09 s** |
| **`swc` devmode** | **0.11 s** |
| Go `go build` | 0.81 s |
| rustc `-C opt-level=0` | 1.50 s |
| gcc `-O0` | 1.74 s |
| rustc `-O` | 2.86 s |
| clang `-O2` | 4.05 s |
| gcc `-O2` | 10.20 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.13 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not change. The first
line measures that. All the other builds start without this code.

Small programs build in 7 to 10 ms: the n-body and Mandelbrot kernels below take that with
`swc`, where gcc needs 30 to 45 ms, clang 50 to 70 ms and rustc 60 to 80 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
30 ms the first time, and a script that imports `core` in about 60 ms. `swc` keeps the code of a
script that ran, so the next run takes 2 to 3 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one: the passes differ by
that much.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **308** | 396 | 391 | 446 | 388 | 345 | 675 |
| Matrix multiply, 1024x1024 f32 | **147** | 151 | 152 | 153 | 154 | 166 | 360 |
| Matrix multiply, transposed | **257** | 566 | 551 | 560 | 1079 | 559 | 646 |
| Matrix multiply, rows as slices | 147 | 157 | 154 | 153 | **146** | 160 | 361 |
| Sieve of Eratosthenes, 100M | **657** | 721 | 739 | 761 | 682 | 676 | 686 |
| Collatz, 6M starts | **742** | 1201 | 1251 | 904 | 913 | 969 | 1374 |
| Mandelbrot, 2400x2400 | **469** | 481 | 528 | 477 | 479 | 480 | 493 |
| Recursive Fibonacci | 362 | **359** | **359** | 545 | 544 | 574 | 1091 |
| Spectral norm | **196** | 378 | 378 | 379 | 378 | 378 | 381 |
| saxpy | **47** | 559 | 1007 | 552 | 553 | 538 | 1338 |
| Complex rotation, split arrays | **65** | 81 | 222 | 75 | 73 | 76 | 404 |
| Integer mix over three arrays | **37** | 58 | 41 | 45 | 45 | 46 | 260 |
| Quicksort | **764** | 765 | 784 | 786 | 789 | 893 | 875 |
| FNV-1a hash | 781 | 890 | 888 | 886 | 887 | **779** | 898 |
| Vector structs passed by value | **6** | 10 | 73 | 21 | 21 | 35 | 40 |
| Trial division | **191** | 315 | 315 | 194 | 194 | 194 | 321 |
| Integer reductions | **23** | 124 | 27 | 111 | 34 | 111 | 226 |
| Byte arithmetic | **10** | 17 | 11 | 14 | 14 | 16 | 516 |

| Program | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| `lz` | 315 | 332 | 320 | 312 | **309** | 395 | 362 |
| `json` | **228** | 332 | 262 | 231 | 232 | 264 | 435 |
| `hashmap` | 216 | **212** | 216 | 219 | 219 | 221 | 268 |
| `rays` | **155** | 175 | 159 | 185 | 168 | 182 | 174 |
| `sha256` | 208 | 219 | **206** | 239 | 225 | 224 | 267 |
| `vm` | 489 | 583 | 589 | 496 | 497 | **476** | 594 |
| `paths` | **177** | 334 | 325 | 323 | 319 | 337 | 359 |
| `words` | **300** | 311 | 308 | 301 | **300** | 337 | 388 |
| `blur` | **27** | 294 | 83 | 105 | 79 | 102 | 376 |
| `fft` | **99** | 102 | 101 | 102 | 105 | 100 | 110 |
| `lu` | **98** | 150 | **98** | 103 | 99 | 105 | 141 |
| `edit` | **206** | 360 | 360 | 258 | 220 | 514 | 516 |
| `queens` | 152 | 173 | **151** | 166 | 156 | 174 | 179 |
| `treap` | 282 | 276 | **274** | 304 | 302 | 288 | 324 |
| `life` | **16** | 333 | 233 | 311 | 315 | 468 | 399 |
| `bigint` | **141** | 152 | 153 | 156 | 153 | 146 | 158 |
| `huffman` | **254** | 310 | 305 | 297 | 302 | 294 | 327 |
| `base64` | **254** | 407 | 315 | 340 | 337 | 355 | 543 |
| `sudoku` | 275 | 285 | **169** | 289 | 196 | 285 | 317 |
| `raster` | 192 | 203 | 174 | 201 | **128** | 207 | 266 |
| `kmeans` | 215 | 279 | **209** | 250 | 218 | 218 | 603 |
| `regex` | 203 | 199 | **190** | 196 | 192 | 255 | 294 |

Against the usual builds, gcc and clang at `-O2`, rustc and Go, Swag has the best time of 33 rows out of 40, and is at
most 4 percent behind the best one on the other seven. With gcc and clang at `-O3` for the same processor, it has the best
time of 27 rows, and is within 3 percent on ten more. It trails on:

- **`sudoku`**, 1.63 times the time of gcc `-O3` v3 and 1.40 times that of clang `-O3` v3.
- **`raster`**, 1.50 times the time of clang `-O3` v3 and 1.10 times that of gcc `-O3` v3.
- **`regex`**, 7 percent behind gcc `-O3` v3.

As a geometric mean, Swag takes this part of the time of the other compilers:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.61 | 0.56 | 0.61 | 0.64 | 0.60 | 0.29 |
| 22 programs | 0.66 | 0.79 | 0.74 | 0.80 | 0.69 | 0.55 |

A program that the compiler was not worked on with says more than one that it was. The last five programs of the table were
written for that, and measured once before any change, on the host of the time and against the usual builds: Swag was the
first on `base64` and `raster`, and behind the best compiler on `kmeans` (10 percent), `sudoku` (15 percent) and `regex`
(24 percent).

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc` computes the result
while it compiles.
