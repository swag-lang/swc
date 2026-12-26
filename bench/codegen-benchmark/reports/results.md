# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1202 in development, commit `a04c64311` for `sparse`, `digits`, `coder`, `vm`, `regex` and `reversi`, the last rows measured, best of 12 to 28 runs, `8acf23955` for `chacha` and `yuv`, `4f9b78da2` for the other rows from `varint` on, `998fadcc8` for `cloth` and `bvh`, `7e36f10d4` for `filter`, `5cd30b274` for the other rows measured last, which the text below names, `f09fc45e6` for those before them, `c564274c2` for `radix` and `median`, `5bdd56973` for `knapsack`, `dct`, `vm` and `regex`, `2a3f23dda` for `sudoku` and `raster`, `ef3caa12d` for the rest, not a published release |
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
| `json` | **253** | 343 | 284 | 255 | 259 | 288 | 476 |
| `hashmap` | 216 | **212** | 216 | 219 | 219 | 221 | 268 |
| `rays` | **155** | 175 | 159 | 185 | 168 | 182 | 174 |
| `sha256` | 208 | 219 | **206** | 239 | 225 | 224 | 267 |
| `vm` | 466 | 636 | 606 | 517 | 485 | **450** | 622 |
| `paths` | **177** | 334 | 325 | 323 | 319 | 337 | 359 |
| `words` | **300** | 311 | 308 | 301 | **300** | 337 | 388 |
| `blur` | **27** | 294 | 83 | 105 | 79 | 102 | 376 |
| `fft` | **99** | 102 | 101 | 102 | 105 | 100 | 110 |
| `lu` | **98** | 150 | **98** | 103 | 99 | 105 | 141 |
| `edit` | **212** | 364 | 363 | 260 | 221 | 543 | 539 |
| `queens` | 152 | 173 | **151** | 166 | 156 | 174 | 179 |
| `treap` | 282 | 276 | **274** | 304 | 302 | 288 | 324 |
| `life` | **17** | 338 | 254 | 313 | 327 | 330 | 418 |
| `bigint` | **146** | 154 | 160 | 157 | 159 | **146** | 161 |
| `huffman` | **270** | 322 | 311 | 310 | 313 | 306 | 336 |
| `base64` | **254** | 407 | 315 | 340 | 337 | 355 | 543 |
| `sudoku` | **150** | 285 | 169 | 289 | 196 | 285 | 317 |
| `raster` | **84** | 203 | 174 | 201 | 128 | 207 | 266 |
| `kmeans` | 215 | 279 | **209** | 250 | 218 | 218 | 603 |
| `regex` | 201 | 223 | 202 | 219 | **196** | 302 | 343 |
| `noise` | **55** | 117 | 96 | 87 | 74 | 96 | 127 |
| `utf8` | 76 | 83 | **74** | 76 | 76 | 94 | 103 |
| `dct` | **52** | 173 | 87 | 109 | 53 | 110 | 282 |
| `lexer` | 210 | 264 | 265 | 250 | 244 | **205** | 242 |
| `knapsack` | **15** | 54 | 54 | 57 | 56 | 55 | 139 |
| `bvh` | **254** | 290 | 291 | 258 | 262 | 281 | 534 |
| `radix` | 469 | 584 | 503 | 519 | **468** | 679 | 716 |
| `floyd` | **99** | 396 | 142 | 264 | 260 | 244 | 382 |
| `stencil` | **371** | 458 | 374 | 462 | 383 | 402 | 881 |
| `adpcm` | **187** | 274 | 271 | 192 | **187** | 195 | 217 |
| `aes` | **248** | 269 | 259 | 268 | 264 | 268 | 287 |
| `expr` | **157** | 175 | 174 | 185 | 210 | 175 | 161 |
| `crc` | **245** | 279 | 272 | 309 | 321 | 303 | 357 |
| `median` | **23** | 392 | 25 | 33 | 25 | 33 | 389 |
| `btree` | **453** | 570 | 563 | 549 | 499 | 494 | 577 |
| `csv` | **165** | 232 | 188 | 183 | 178 | 187 | 230 |
| `fannkuch` | 153 | 172 | 166 | 185 | 177 | **151** | 179 |
| `hull` | **156** | 194 | 189 | 167 | 196 | 192 | 203 |
| `suffix` | **124** | 136 | 135 | **124** | 127 | 133 | 180 |
| `trie` | **168** | 181 | 176 | 185 | 175 | 171 | 221 |
| `reversi` | 124 | 230 | 127 | 143 | **122** | 147 | 249 |
| `cloth` | **296** | 352 | 394 | 315 | 322 | 359 | 320 |
| `resize` | **45** | 122 | 106 | 104 | 65 | 86 | 117 |
| `skin` | **54** | 69 | 79 | 143 | 104 | 98 | 124 |
| `filter` | **86** | 152 | 115 | 149 | 89 | 116 | 150 |
| `poker` | **189** | 308 | 195 | 224 | 196 | 345 | 384 |
| `coder` | **104** | 117 | 125 | 126 | 108 | 123 | 194 |
| `wrap` | 90 | 94 | 96 | 97 | **89** | 90 | 118 |
| `chacha` | **113** | 275 | 132 | 133 | **113** | 127 | 160 |
| `varint` | **331** | 350 | 338 | 361 | 362 | 370 | 476 |
| `sparse` | 165 | 184 | 161 | **152** | 175 | 199 | 322 |
| `merge` | 442 | 449 | **438** | 515 | 516 | 447 | 483 |
| `label` | **141** | 181 | 170 | 172 | 178 | 177 | 381 |
| `digits` | **198** | 218 | 224 | 213 | 241 | 199 | 299 |
| `yuv` | **67** | 257 | 186 | 215 | 99 | 253 | 333 |

Of these 75 rows, Swag has the best time of 56, equal ones included, and is within 3 percent on 17 more. It trails
most on `sparse`, whose time was 184 before the short loops started where one line of the cache holds them. `digits` had 261,
before the comparison of a quotient became one of the number that is divided. Two of the seven new programs, from `chacha`
to `yuv`, made the compiler better, and their first times were, for Swag and the best
of the others: `yuv` 242 and 117, and `chacha` 155 and 112. The programs from `reversi` to `wrap` are the ones before. Three of them made the
compiler better, and their first times were, for Swag and the best of the others: `filter` 132 and 104, `resize` 96 and 60, `poker`
297 and 171.

The eight new rows, `trie`, `lexer`, `csv` and `fannkuch` are of December 26, 2026, with commit `5cd30b274`, best of 6 to 26 runs;
`reversi` has the commit that follows it. `cloth` and `reversi` have two speeds, 20 percent apart, that change from one run to the next with
the addresses that the system gives to the process: with every compiler but Go, the median of `cloth` is about 400 and the one of
`reversi` about 145.

The other measures are of December 25, 2026. The last ones, best of 7 runs in two passes, are for `hull`, `fannkuch`, and
`adpcm`, `aes`, `bigint`, `btree`, `bvh`, `crc`, `csv`, `edit`, `floyd`, `huffman`, `json`, `lexer`, `life`, `noise`,
`stencil` and `utf8`, whose code changed. The memory of the host was slow during these passes: more than 200 ns for an access
out of the level 2 cache, and `sieve` took 2.3 times its usual time with every compiler. So a row was only replaced when the
other compilers were within 8 percent of their previous times. The code of `base64`, `fft`, `hashmap`, `lu`, `lz`, `raster`,
`treap`, `words` and others changed too, but they keep their times. Those of `suffix` come from an earlier pass
of 2 runs, before the memory slowed down, and are the least sure.

`expr` was measured again after that, best of 11 to 13 runs. The time that it had before, 193, was measured with older code.

The place of the code moves some programs more than the compiler does. The same code, with a few instructions more before it,
gives these times, in milliseconds, against the best other build of the same pass. So the last places of these rows are not
told by one build:

| Row | Swag, 4 to 6 places | Best other |
|---|---:|---:|
| `vm` | 464 to 556 | 488, rustc `-O` |
| `regex` | 203 to 237 | 224, gcc `-O3` v3 |
| `coder` | 106 to 120 | 105, clang `-O3` v3 |
| `reversi` | 111 to 114 | 113, gcc `-O3` v3 |
| `filter` | 85 to 100 | 105, clang `-O3` v3 |
| `sparse` | 160 to 171 | 159, clang `-O2` |
| `digits` | 211 to 245 | 228, rustc `-O` |

`cloth` and `bvh` have two speeds, with every compiler measured, so their medians say more: 378 for `cloth`, against 398 with rustc
`-O`, and 268 for `bvh`, against 261 with clang `-O2`. They keep an addition, not a fused multiplication, in the sums
of products that a square root waits for, which took 6 percent of the time of `cloth`.

As a geometric mean, Swag takes this part of the time of the other compilers:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.61 | 0.56 | 0.61 | 0.64 | 0.60 | 0.29 |
| 57 programs | 0.63 | 0.77 | 0.73 | 0.80 | 0.71 | 0.52 |

### Distance to the best of the others

Each row against the fastest of the six other builds, in milliseconds. A negative number means that Swag takes less time.

At least 5 percent ahead, 30 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `life` | 17 | 254, gcc `-O3` v3 | -93% |
| saxpy | 47 | 538, rustc `-O` | -91% |
| `knapsack` | 15 | 54, gcc `-O2` | -72% |
| `blur` | 27 | 79, clang `-O3` v3 | -66% |
| Matrix multiply, transposed | 257 | 551, gcc `-O3` v3 | -53% |
| Spectral norm | 196 | 378, gcc `-O2` | -48% |
| `paths` | 177 | 319, clang `-O3` v3 | -45% |
| Vector structs passed by value | 6 | 10, gcc `-O2` | -40% |
| `raster` | 84 | 128, clang `-O3` v3 | -34% |
| `yuv` | 67 | 99, clang `-O3` v3 | -32% |
| `resize` | 45 | 65, clang `-O3` v3 | -31% |
| `floyd` | 99 | 142, gcc `-O3` v3 | -30% |
| `noise` | 55 | 74, clang `-O3` v3 | -26% |
| `skin` | 54 | 69, gcc `-O2` | -22% |
| `base64` | 254 | 315, gcc `-O3` v3 | -19% |
| Collatz, 6M starts | 742 | 904, clang `-O2` | -18% |
| `label` | 141 | 170, gcc `-O3` v3 | -17% |
| Integer reductions | 23 | 27, gcc `-O3` v3 | -15% |
| `huffman` | 270 | 306, rustc `-O` | -12% |
| `sudoku` | 150 | 169, gcc `-O3` v3 | -11% |
| Complex rotation, split arrays | 65 | 73, clang `-O3` v3 | -11% |
| N-body, 10M steps | 308 | 345, rustc `-O` | -11% |
| `crc` | 245 | 272, gcc `-O3` v3 | -10% |
| Integer mix over three arrays | 37 | 41, gcc `-O3` v3 | -10% |
| Byte arithmetic | 10 | 11, gcc `-O3` v3 | -9% |
| `btree` | 453 | 494, rustc `-O` | -8% |
| `median` | 23 | 25, gcc `-O3` v3 | -8% |
| `csv` | 165 | 178, clang `-O3` v3 | -7% |
| `hull` | 156 | 167, clang `-O2` | -7% |
| `cloth` | 296 | 315, clang `-O2` | -6% |

From 5 percent ahead to 4 percent behind, 44 rows, where the order can change from one pass to the next:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `aes` | 248 | 259, gcc `-O3` v3 | -4% |
| `edit` | 212 | 221, clang `-O3` v3 | -4% |
| `coder` | 104 | 108, clang `-O3` v3 | -4% |
| `filter` | 86 | 89, clang `-O3` v3 | -3% |
| `poker` | 189 | 195, gcc `-O3` v3 | -3% |
| Sieve of Eratosthenes, 100M | 657 | 676, rustc `-O` | -3% |
| Matrix multiply, 1024x1024 f32 | 147 | 151, gcc `-O2` | -3% |
| `rays` | 155 | 159, gcc `-O3` v3 | -3% |
| `expr` | 157 | 161, Go | -2% |
| `varint` | 331 | 338, gcc `-O3` v3 | -2% |
| `dct` | 52 | 53, clang `-O3` v3 | -2% |
| `trie` | 168 | 171, rustc `-O` | -2% |
| Mandelbrot, 2400x2400 | 469 | 477, clang `-O2` | -2% |
| `bvh` | 254 | 258, clang `-O2` | -2% |
| Trial division | 191 | 194, clang `-O2` | -2% |
| `fft` | 99 | 100, rustc `-O` | -1% |
| `stencil` | 371 | 374, gcc `-O3` v3 | -1% |
| `json` | 253 | 255, clang `-O2` | -1% |
| `digits` | 198 | 199, rustc `-O` | -1% |
| Quicksort | 764 | 765, gcc `-O2` | 0% |
| `words` | 300 | 300, clang `-O3` v3 | 0% |
| `lu` | 98 | 98, gcc `-O3` v3 | 0% |
| `bigint` | 146 | 146, rustc `-O` | 0% |
| `adpcm` | 187 | 187, clang `-O3` v3 | 0% |
| `suffix` | 124 | 124, clang `-O2` | 0% |
| `chacha` | 113 | 113, clang `-O3` v3 | 0% |
| `radix` | 469 | 468, clang `-O3` v3 | 0% |
| FNV-1a hash | 781 | 779, rustc `-O` | 0% |
| `queens` | 152 | 151, gcc `-O3` v3 | +1% |
| Matrix multiply, rows as slices | 147 | 146, clang `-O3` v3 | +1% |
| Recursive Fibonacci | 362 | 359, gcc `-O2` | +1% |
| `merge` | 442 | 438, gcc `-O3` v3 | +1% |
| `sha256` | 208 | 206, gcc `-O3` v3 | +1% |
| `wrap` | 90 | 89, clang `-O3` v3 | +1% |
| `fannkuch` | 153 | 151, rustc `-O` | +1% |
| `reversi` | 124 | 122, clang `-O3` v3 | +2% |
| `hashmap` | 216 | 212, gcc `-O2` | +2% |
| `lz` | 315 | 309, clang `-O3` v3 | +2% |
| `lexer` | 210 | 205, rustc `-O` | +2% |
| `regex` | 201 | 196, clang `-O3` v3 | +3% |
| `utf8` | 76 | 74, gcc `-O3` v3 | +3% |
| `kmeans` | 215 | 209, gcc `-O3` v3 | +3% |
| `treap` | 282 | 274, gcc `-O3` v3 | +3% |
| `vm` | 466 | 450, rustc `-O` | +4% |

Behind, 1 row:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `sparse` | 165 | 152, clang `-O2` | +9% |

A program that the compiler was not worked on with says more than one that it was. The five programs from
`base64` to `regex` were written for that, and measured once before any change, on the host of the time and against the usual builds: Swag was the
first on `base64` and `raster`, and behind the best compiler on `kmeans` (10 percent), `sudoku` (15 percent) and `regex`
(24 percent).

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc` computes the result
while it compiles.
