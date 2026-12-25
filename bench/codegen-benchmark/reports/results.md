# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1202 in development, commit `c564274c2` for `json`, `radix`, `aes` and the last four programs, `5bdd56973` for the 11 others that the text below names, `2a3f23dda` for `sudoku` and `raster`, `ef3caa12d` for the rest, not a published release |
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
| `json` | 251 | 343 | 270 | **240** | 248 | 279 | 461 |
| `hashmap` | 216 | **212** | 216 | 219 | 219 | 221 | 268 |
| `rays` | **155** | 175 | 159 | 185 | 168 | 182 | 174 |
| `sha256` | 208 | 219 | **206** | 239 | 225 | 224 | 267 |
| `vm` | 535 | 611 | 635 | 546 | 519 | **511** | 629 |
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
| `sudoku` | **150** | 285 | 169 | 289 | 196 | 285 | 317 |
| `raster` | **84** | 203 | 174 | 201 | 128 | 207 | 266 |
| `kmeans` | 215 | 279 | **209** | 250 | 218 | 218 | 603 |
| `regex` | 205 | 203 | **193** | 200 | 194 | 268 | 296 |
| `noise` | **54** | 119 | 95 | 84 | 71 | 93 | 126 |
| `utf8` | 75 | 79 | 75 | 83 | **74** | 92 | 104 |
| `dct` | **52** | 173 | 87 | 109 | 53 | 110 | 282 |
| `lexer` | 211 | 241 | 252 | 217 | 225 | **201** | 248 |
| `knapsack` | **15** | 54 | 54 | 57 | 56 | 55 | 139 |
| `bvh` | 245 | 251 | 256 | 230 | **226** | 241 | 487 |
| `radix` | 469 | 584 | 503 | 519 | **468** | 679 | 716 |
| `floyd` | **99** | 358 | 138 | 267 | 241 | 241 | 404 |
| `stencil` | 372 | 499 | **368** | 418 | 373 | 409 | 921 |
| `adpcm` | 190 | 271 | 263 | 194 | **189** | 198 | 219 |
| `aes` | **228** | 246 | 239 | 272 | 255 | 260 | 262 |
| `expr` | 193 | 171 | 178 | 187 | 204 | 174 | **155** |
| `crc` | **234** | 257 | 256 | 284 | 297 | 277 | 330 |
| `median` | **23** | 392 | 25 | 33 | 25 | 33 | 389 |
| `btree` | **509** | 570 | 611 | 585 | 577 | 533 | 575 |
| `csv` | 189 | 212 | **170** | 184 | 177 | 191 | 239 |

Of these 56 rows, Swag has the best time of 36 and is within 3 percent on thirteen more. It trails on `bvh`, `csv`,
`expr`, `json`, `lexer`, `regex` and `vm`. The ten programs from `radix` to `csv` are new. The first times of the last
four were, for Swag and the best of the others: `crc` 241 and 265, `median` 37 and 28, `csv` 206 and 177. `btree` was
measured again with the same nodes in the four languages.

The measures are of December 25, 2026, best of three passes of 5. They are for the new programs, and for those whose code
changed since the previous report: `knapsack`, `dct`, `noise`, `bvh`, `lexer`, `vm`, `regex` and `json`. The other
rows keep their times. Those of `btree` differ by up to 25 percent between the passes.

As a geometric mean, Swag takes this part of the time of the other compilers:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.61 | 0.56 | 0.61 | 0.64 | 0.60 | 0.29 |
| 38 programs | 0.60 | 0.77 | 0.72 | 0.79 | 0.69 | 0.50 |

### Distance to the best of the others

Each row against the fastest of the six other builds, in milliseconds. A negative number means that Swag takes less time.

At least 5 percent ahead, 23 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `life` | 16 | 233, gcc `-O3` v3 | -93% |
| saxpy | 47 | 538, rustc `-O` | -91% |
| `knapsack` | 15 | 54, gcc `-O2` | -72% |
| `blur` | 27 | 79, clang `-O3` v3 | -66% |
| Matrix multiply, transposed | 257 | 551, gcc `-O3` v3 | -53% |
| Spectral norm | 196 | 378, gcc `-O2` | -48% |
| `paths` | 177 | 319, clang `-O3` v3 | -45% |
| Vector structs passed by value | 6 | 10, gcc `-O2` | -40% |
| `raster` | 84 | 128, clang `-O3` v3 | -34% |
| `floyd` | 99 | 138, gcc `-O3` v3 | -28% |
| `noise` | 54 | 71, clang `-O3` v3 | -24% |
| `base64` | 254 | 315, gcc `-O3` v3 | -19% |
| Collatz, 6M starts | 742 | 904, clang `-O2` | -18% |
| Integer reductions | 23 | 27, gcc `-O3` v3 | -15% |
| `huffman` | 254 | 294, rustc `-O` | -14% |
| `sudoku` | 150 | 169, gcc `-O3` v3 | -11% |
| Complex rotation, split arrays | 65 | 73, clang `-O3` v3 | -11% |
| N-body, 10M steps | 308 | 345, rustc `-O` | -11% |
| Integer mix over three arrays | 37 | 41, gcc `-O3` v3 | -10% |
| Byte arithmetic | 10 | 11, gcc `-O3` v3 | -9% |
| `crc` | 234 | 256, gcc `-O3` v3 | -9% |
| `median` | 23 | 25, gcc `-O3` v3 | -8% |
| `edit` | 206 | 220, clang `-O3` v3 | -6% |

Within 4 percent, 26 rows, where the order can change from one pass to the next:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `aes` | 228 | 239, gcc `-O3` v3 | -5% |
| `btree` | 509 | 533, rustc `-O` | -5% |
| `bigint` | 141 | 146, rustc `-O` | -3% |
| Sieve of Eratosthenes, 100M | 657 | 676, rustc `-O` | -3% |
| Matrix multiply, 1024x1024 f32 | 147 | 151, gcc `-O2` | -3% |
| `rays` | 155 | 159, gcc `-O3` v3 | -3% |
| `dct` | 52 | 53, clang `-O3` v3 | -2% |
| Mandelbrot, 2400x2400 | 469 | 477, clang `-O2` | -2% |
| Trial division | 191 | 194, clang `-O2` | -2% |
| `fft` | 99 | 100, rustc `-O` | -1% |
| Quicksort | 764 | 765, gcc `-O2` | 0% |
| `lu` | 98 | 98, gcc `-O3` v3 | 0% |
| `words` | 300 | 300, clang `-O3` v3 | 0% |
| `radix` | 469 | 468, clang `-O3` v3 | 0% |
| FNV-1a hash | 781 | 779, rustc `-O` | 0% |
| `adpcm` | 190 | 189, clang `-O3` v3 | +1% |
| `queens` | 152 | 151, gcc `-O3` v3 | +1% |
| Matrix multiply, rows as slices | 147 | 146, clang `-O3` v3 | +1% |
| Recursive Fibonacci | 362 | 359, gcc `-O2` | +1% |
| `sha256` | 208 | 206, gcc `-O3` v3 | +1% |
| `stencil` | 372 | 368, gcc `-O3` v3 | +1% |
| `utf8` | 75 | 74, clang `-O3` v3 | +1% |
| `hashmap` | 216 | 212, gcc `-O2` | +2% |
| `lz` | 315 | 309, clang `-O3` v3 | +2% |
| `kmeans` | 215 | 209, gcc `-O3` v3 | +3% |
| `treap` | 282 | 274, gcc `-O3` v3 | +3% |

Behind, 7 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `json` | 251 | 240, clang `-O2` | +5% |
| `vm` | 535 | 511, rustc `-O` | +5% |
| `lexer` | 211 | 201, rustc `-O` | +5% |
| `regex` | 205 | 193, gcc `-O3` v3 | +6% |
| `bvh` | 245 | 226, clang `-O3` v3 | +8% |
| `csv` | 189 | 170, gcc `-O3` v3 | +11% |
| `expr` | 193 | 155, Go | +25% |

A program that the compiler was not worked on with says more than one that it was. The five programs from
`base64` to `regex` were written for that, and measured once before any change, on the host of the time and against the usual builds: Swag was the
first on `base64` and `raster`, and behind the best compiler on `kmeans` (10 percent), `sudoku` (15 percent) and `regex`
(24 percent).

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc` computes the result
while it compiles.
