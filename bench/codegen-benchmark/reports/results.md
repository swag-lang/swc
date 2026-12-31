# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1203 in development, commit `0bebfd7a4f`, not a published release |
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
| **`swc` devmode** | **0.17 s** |
| Go `go build` | 1.09 s |
| rustc `-C opt-level=0` | 1.92 s |
| gcc `-O0` | 2.31 s |
| rustc `-O` | 3.58 s |
| clang `-O2` | 5.50 s |
| gcc `-O2` | 14.38 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.17 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not change. The first
line measures that. All the other builds start without this code.

Small programs build in 10 to 13 ms: the n-body and Mandelbrot kernels below take that with `swc`, where
gcc needs 43 to 64 ms, clang 79 to 107 ms and rustc 88 to 145 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
60 ms the first time, and a script that imports `core` in about 120 ms. `swc` keeps the code of a
script that ran, so the next run takes 2 to 4 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one. The host is
a shared cloud machine: timings on it move by several percent from one run to the next, and by 15 percent or
more for some rows.

Each turn of a repeated loop depends on the turns before it, and each call of `fib` has its own arguments, so
that no compiler can skip the work or reuse a result.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **349** | 469 | 462 | 531 | 460 | 400 | 799 |
| Matrix multiply, 1024x1024 f32 | 171 | 190 | **161** | 183 | 164 | 237 | 460 |
| Matrix multiply, transposed | 717 | 696 | **684** | 702 | 1298 | 706 | 889 |
| Matrix multiply, rows as slices | 173 | 206 | **171** | 201 | 174 | 215 | 461 |
| Sieve of Eratosthenes, 100M | 1349 | 1357 | 1357 | 1231 | **1117** | 1300 | 1318 |
| Collatz, 6M starts | **883** | 1409 | 1492 | 1066 | 1061 | 1172 | 1646 |
| Mandelbrot, 2400x2400 | **531** | 559 | 620 | 555 | 569 | 581 | 592 |
| Recursive Fibonacci | **582** | 606 | 608 | 839 | 845 | 718 | 1194 |
| Spectral norm | 449 | 444 | **442** | 450 | 449 | 449 | 447 |
| saxpy | **609** | 630 | 1183 | 614 | 614 | 611 | 1926 |
| Complex rotation, split arrays | **77** | 100 | 261 | 92 | 85 | 92 | 475 |
| Integer mix over three arrays | **51** | 77 | 60 | 71 | 70 | 72 | 323 |
| Quicksort | **914** | 920 | 951 | 953 | 945 | 1044 | 1051 |
| FNV-1a hash | **928** | 1062 | 1066 | 1066 | 1063 | 934 | 1078 |
| Vector structs passed by value | **8** | 12 | 87 | 25 | 25 | 41 | 47 |
| Trial division | 224 | 374 | 371 | 223 | **222** | 231 | 379 |
| Integer reductions | **35** | 152 | 38 | 148 | 48 | 148 | 316 |
| Byte arithmetic | **16** | 24 | 18 | 20 | 21 | 26 | 617 |

| Program | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| `lz` | **314** | 398 | 384 | 376 | 381 | 477 | 435 |
| `json` | **280** | 398 | 316 | 282 | 285 | 327 | 532 |
| `hashmap` | 282 | **276** | 284 | 292 | 285 | 292 | 359 |
| `rays` | **184** | 212 | 190 | 218 | 201 | 196 | 209 |
| `sha256` | 253 | 265 | **246** | 291 | 269 | 259 | 325 |
| `vm` | **553** | 695 | 705 | 598 | 578 | 560 | 716 |
| `paths` | **221** | 399 | 394 | 393 | 386 | 396 | 434 |
| `words` | **399** | 419 | 408 | 413 | 410 | 442 | 502 |
| `blur` | **38** | 370 | 105 | 128 | 109 | 131 | 463 |
| `fft` | 144 | 142 | **140** | 145 | 141 | 145 | 160 |
| `lu` | 120 | 194 | 122 | 139 | **118** | 137 | 188 |
| `edit` | **247** | 427 | 428 | 306 | 261 | 259 | 613 |
| `queens` | 182 | 207 | **180** | 198 | 185 | 206 | 212 |
| `treap` | 391 | **355** | 362 | 407 | 395 | 383 | 412 |
| `life` | **19** | 388 | 280 | 370 | 380 | 516 | 475 |
| `bigint` | **161** | 176 | 174 | 178 | 177 | 166 | 187 |
| `huffman` | 354 | 370 | 361 | 353 | **352** | 369 | 388 |
| `base64` | **300** | 469 | 417 | 430 | 405 | 465 | 657 |
| `sudoku` | **179** | 342 | 203 | 344 | 235 | 360 | 376 |
| `raster` | **134** | 255 | 223 | 253 | 174 | 768 | 333 |
| `kmeans` | **306** | 382 | 339 | 346 | 309 | 361 | 733 |
| `regex` | **216** | 242 | 229 | 239 | 233 | 306 | 352 |
| `noise` | **64** | 138 | 111 | 99 | 83 | 111 | 148 |
| `utf8` | 81 | 87 | 82 | 83 | **79** | 101 | 113 |
| `dct` | **62** | 207 | 104 | 129 | 64 | 112 | 332 |
| `lexer` | 234 | 281 | 288 | 258 | 248 | **223** | 294 |
| `knapsack` | **19** | 66 | 66 | 67 | 66 | 62 | 163 |
| `bvh` | 266 | 293 | 307 | **262** | 270 | 316 | 588 |
| `radix` | **434** | 626 | 564 | 491 | 482 | 639 | 764 |
| `floyd` | **107** | 425 | 170 | 313 | 302 | 285 | 442 |
| `stencil` | 387 | 489 | **386** | 440 | 396 | 424 | 978 |
| `adpcm` | **203** | 319 | 307 | 219 | 214 | 223 | 246 |
| `aes` | **273** | 292 | 283 | 312 | 301 | 303 | 308 |
| `expr` | **186** | 208 | 206 | 222 | 248 | 211 | 191 |
| `crc` | **266** | 292 | 293 | 344 | 343 | 349 | 382 |
| `median` | **25** | 459 | 29 | 39 | 30 | 41 | 458 |
| `btree` | **443** | 567 | 561 | 600 | 575 | 532 | 570 |
| `csv` | 199 | 241 | **195** | 206 | 206 | 213 | 284 |
| `fannkuch` | 182 | 218 | 187 | 196 | 199 | **181** | 202 |
| `trie` | **166** | 186 | 185 | 192 | 193 | 192 | 247 |
| `hull` | 192 | 222 | 222 | **190** | 234 | 216 | 240 |
| `suffix` | **145** | 169 | 169 | 157 | 155 | 173 | 224 |
| `filter` | **93** | 155 | 133 | 155 | 99 | 133 | 173 |
| `poker` | **208** | 384 | 220 | 247 | 219 | 382 | 425 |
| `coder` | **125** | 146 | 149 | 141 | 134 | 143 | 241 |
| `wrap` | **95** | 113 | 109 | 114 | 100 | 101 | 134 |
| `reversi` | **144** | 242 | 145 | 153 | 146 | 155 | 270 |
| `cloth` | **385** | 402 | 419 | 416 | 416 | 483 | 410 |
| `resize` | **48** | 122 | 111 | 110 | 65 | 90 | 124 |
| `skin` | **56** | 74 | 86 | 156 | 105 | 110 | 163 |
| `chacha` | 185 | 291 | 167 | 166 | **143** | 149 | 204 |
| `varint` | 349 | 368 | **344** | 360 | 363 | 379 | 502 |
| `sparse` | 170 | 186 | 162 | **159** | 185 | 198 | 330 |
| `merge` | **424** | 452 | 453 | 515 | 516 | 455 | 482 |
| `label` | **157** | 183 | 176 | 178 | 180 | 177 | 387 |
| `digits` | **253** | 265 | 265 | 272 | 269 | 255 | 313 |
| `yuv` | **79** | 245 | 223 | 258 | 120 | 258 | 372 |

Of the 75 rows, Swag is at least 4 percent ahead of the best of the others on 37, less than 4 percent
from it on 31, and at least 4 percent behind on 7. It has the shortest time alone on 52 rows and shares
it on none, and another compiler has it on 23.

`release-safe`, the same programs with runtime safety, takes 1.200 times the time of `release` on the 75
rows as a geometric mean, and 1.065 times as a median.

As a geometric mean, Swag takes this part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.77 | 0.71 | 0.77 | 0.82 | 0.74 | 0.37 |
| 57 programs | 0.64 | 0.77 | 0.73 | 0.80 | 0.71 | 0.52 |

### Distance to the best of the others

Each row against the fastest of the six other builds, in milliseconds. A negative number means that
Swag takes less time.

At least 4 percent ahead, 37 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `life` | 19 | 280, gcc `-O3` v3 | -93% |
| `knapsack` | 19 | 62, rustc `-O` | -69% |
| `blur` | 38 | 105, gcc `-O3` v3 | -64% |
| `paths` | 221 | 386, clang `-O3` v3 | -43% |
| `floyd` | 107 | 170, gcc `-O3` v3 | -37% |
| `yuv` | 79 | 120, clang `-O3` v3 | -34% |
| Vector structs passed by value | 8 | 12, gcc `-O2` | -33% |
| `resize` | 48 | 65, clang `-O3` v3 | -26% |
| `base64` | 300 | 405, clang `-O3` v3 | -26% |
| `skin` | 56 | 74, gcc `-O2` | -24% |
| `raster` | 134 | 174, clang `-O3` v3 | -23% |
| `noise` | 64 | 83, clang `-O3` v3 | -23% |
| Collatz, 6M starts | 883 | 1061, clang `-O3` v3 | -17% |
| `btree` | 443 | 532, rustc `-O` | -17% |
| `lz` | 314 | 376, clang `-O2` | -16% |
| Integer mix over three arrays | 51 | 60, gcc `-O3` v3 | -15% |
| `median` | 25 | 29, gcc `-O3` v3 | -14% |
| N-body, 10M steps | 349 | 400, rustc `-O` | -13% |
| `sudoku` | 179 | 203, gcc `-O3` v3 | -12% |
| Byte arithmetic | 16 | 18, gcc `-O3` v3 | -11% |
| `label` | 157 | 176, gcc `-O3` v3 | -11% |
| `trie` | 166 | 185, gcc `-O3` v3 | -10% |
| `radix` | 434 | 482, clang `-O3` v3 | -10% |
| Complex rotation, split arrays | 77 | 85, clang `-O3` v3 | -9% |
| `crc` | 266 | 292, gcc `-O2` | -9% |
| Integer reductions | 35 | 38, gcc `-O3` v3 | -8% |
| `coder` | 125 | 134, clang `-O3` v3 | -7% |
| `suffix` | 145 | 155, clang `-O3` v3 | -6% |
| `merge` | 424 | 452, gcc `-O2` | -6% |
| `filter` | 93 | 99, clang `-O3` v3 | -6% |
| `regex` | 216 | 229, gcc `-O3` v3 | -6% |
| `adpcm` | 203 | 214, clang `-O3` v3 | -5% |
| `poker` | 208 | 219, clang `-O3` v3 | -5% |
| `wrap` | 95 | 100, clang `-O3` v3 | -5% |
| `edit` | 247 | 259, rustc `-O` | -5% |
| Mandelbrot, 2400x2400 | 531 | 555, clang `-O2` | -4% |
| `cloth` | 385 | 402, gcc `-O2` | -4% |

Less than 4 percent apart, 31 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| Recursive Fibonacci | 582 | 606, gcc `-O2` | -4% |
| `aes` | 273 | 283, gcc `-O3` v3 | -4% |
| `rays` | 184 | 190, gcc `-O3` v3 | -3% |
| `dct` | 62 | 64, clang `-O3` v3 | -3% |
| `bigint` | 161 | 166, rustc `-O` | -3% |
| `expr` | 186 | 191, Go | -3% |
| `words` | 399 | 408, gcc `-O3` v3 | -2% |
| `vm` | 553 | 560, rustc `-O` | -1% |
| `kmeans` | 306 | 309, clang `-O3` v3 | -1% |
| `digits` | 253 | 255, rustc `-O` | -1% |
| `json` | 280 | 282, clang `-O2` | -1% |
| `reversi` | 144 | 145, gcc `-O3` v3 | -1% |
| Quicksort | 914 | 920, gcc `-O2` | -1% |
| FNV-1a hash | 928 | 934, rustc `-O` | -1% |
| saxpy | 609 | 611, rustc `-O` | 0% |
| `stencil` | 387 | 386, gcc `-O3` v3 | 0% |
| `fannkuch` | 182 | 181, rustc `-O` | +1% |
| `huffman` | 354 | 352, clang `-O3` v3 | +1% |
| Trial division | 224 | 222, clang `-O3` v3 | +1% |
| `hull` | 192 | 190, clang `-O2` | +1% |
| `queens` | 182 | 180, gcc `-O3` v3 | +1% |
| Matrix multiply, rows as slices | 173 | 171, gcc `-O3` v3 | +1% |
| `varint` | 349 | 344, gcc `-O3` v3 | +1% |
| `bvh` | 266 | 262, clang `-O2` | +2% |
| Spectral norm | 449 | 442, gcc `-O3` v3 | +2% |
| `lu` | 120 | 118, clang `-O3` v3 | +2% |
| `csv` | 199 | 195, gcc `-O3` v3 | +2% |
| `hashmap` | 282 | 276, gcc `-O2` | +2% |
| `utf8` | 81 | 79, clang `-O3` v3 | +3% |
| `sha256` | 253 | 246, gcc `-O3` v3 | +3% |
| `fft` | 144 | 140, gcc `-O3` v3 | +3% |

At least 4 percent behind, 7 rows:

| Row | Swag | Best other | Swag against it |
|---|---:|---:|---:|
| `chacha` | 185 | 143, clang `-O3` v3 | +29% |
| Sieve of Eratosthenes, 100M | 1349 | 1117, clang `-O3` v3 | +21% |
| `treap` | 391 | 355, gcc `-O2` | +10% |
| `sparse` | 170 | 159, clang `-O2` | +7% |
| Matrix multiply, 1024x1024 f32 | 171 | 161, gcc `-O3` v3 | +6% |
| `lexer` | 234 | 223, rustc `-O` | +5% |
| Matrix multiply, transposed | 717 | 684, gcc `-O3` v3 | +5% |

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors it.
The optimizations that only programs of this benchmark reached were removed from `swc` before this
measurement.
