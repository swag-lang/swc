# Code generation and compile times

| Item | Value |
|---|---|
| `swc` | 0.1.1203 in development, source commit `1fdef8a3f2` (not a published release) |
| `swc` SHA-256 | `bcb191892146956146f4e15ef440415d5fa7f8d99f44afa7b4301168cbf71315` |
| Date | January 1, 2027 |
| Host | Linux x86-64, Intel Xeon Platinum 8573C, shared cloud VM; five visible CPUs, quota of four CPUs, 16 GiB memory limit |
| Environment | Debian trixie container on that VM |
| Reference compilers | GCC 14.2.0, Clang 19.1.7, rustc 1.85.1, Go 1.24.4 |
| Runs | One complete run; best of five per program, alternating build order, CPU 2; compile times best of three |
| Correctness | All output fields agreed across all eight builds and runs for each program |

The runner reports the best of five whole-process times, rounded to milliseconds; its individual
samples are not retained. The smallest displayed time is a numeric observation, not proof of a lead:
close differences need repeated blocks and sample dispersion. The machine is shared, so even larger
differences can be affected by load. Do not mix these rows with a later run.

Against the fastest displayed reference, release has the smallest time on 43 rows, ties on 1,
and is slower on 31. These counts do not establish the campaign's repeatable-lead target.
The geometric mean of `release-safe / release` is 1.185; its median is
1.035. Ratios use the rounded displayed times.

## Compilation

The 4,000-function test builds and links one file of independent integer loops. `swc` uses the
four-CPU quota unless `-j 1` is given. Incremental compilation changes one function; the Go
standard library was already built. Times are the best of three.

| Compiler | Time (s) |
|---|---:|
| swc release, one function changed | 0.160 |
| swc release | 0.224 |
| swc devmode | 0.456 |
| Go `go build` | 3.591 |
| rustc `-C opt-level=0` | 8.294 |
| gcc `-O0` | 3.852 |
| rustc `-O` | 16.490 |
| clang `-O2` | 9.214 |
| gcc `-O2` | 25.489 |

`swc release -j 1` took 0.306 s.

## Small programs and scripts

| Test | Time (s) |
|---|---:|
| nbody swc release | 0.025 |
| nbody gcc -O2 | 0.090 |
| nbody clang -O2 | 0.178 |
| nbody rustc -O3 | 0.378 |
| mandel swc release | 0.012 |
| mandel gcc -O2 | 0.072 |
| mandel clang -O2 | 0.121 |
| mandel rustc -O3 | 0.385 |
| hello, first run | 0.160 |
| hello, next runs | 0.009 |
| core, first run | 0.379 |
| core, next runs | 0.007 |

## Program times

`R / best` is release divided by the fastest of the six references. `Safe / R` is release-safe divided by release. Values are milliseconds and ratios are based on rounded displayed values.

| Program | Release | Safe | GCC O2 | GCC O3 v3 | Clang O2 | Clang O3 v3 | Rust | Go | R / best | Safe / R |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `nbody` | 719 | 978 | 947 | 884 | 1040 | 693 | 782 | 1655 | 1.038 | 1.360 |
| `matmul` | 380 | 369 | 377 | 316 | 345 | 323 | 477 | 1455 | 1.203 | 0.971 |
| `matmulT` | 1249 | 1308 | 1280 | 1261 | 1243 | 2430 | 1242 | 1732 | 1.006 | 1.047 |
| `matmulS` | 369 | 368 | 442 | 313 | 423 | 383 | 443 | 1346 | 1.179 | 0.997 |
| `sieve` | 1839 | 1856 | 1865 | 1794 | 1814 | 1775 | 1811 | 1711 | 1.075 | 1.009 |
| `collatz` | 1676 | 1692 | 2715 | 2533 | 1968 | 1997 | 1956 | 3245 | 0.857 | 1.010 |
| `mandel` | 1098 | 966 | 1042 | 960 | 1051 | 946 | 1010 | 1064 | 1.161 | 0.880 |
| `fib` | 962 | 1556 | 1022 | 1003 | 1363 | 1361 | 1158 | 1965 | 0.959 | 1.617 |
| `spectral` | 718 | 712 | 723 | 723 | 711 | 723 | 710 | 731 | 1.011 | 0.992 |
| `saxpy` | 998 | 969 | 954 | 1916 | 967 | 977 | 971 | 2110 | 1.046 | 0.971 |
| `cmul` | 117 | 116 | 147 | 423 | 151 | 130 | 158 | 765 | 0.900 | 0.991 |
| `imix` | 82 | 522 | 121 | 85 | 108 | 107 | 113 | 511 | 0.965 | 6.366 |
| `qsort` | 1528 | 1663 | 1559 | 1573 | 1542 | 1555 | 1717 | 1751 | 0.991 | 1.088 |
| `fnv` | 1526 | 1493 | 1737 | 1741 | 1485 | 1471 | 1496 | 1750 | 1.037 | 0.978 |
| `particles` | 8 | 10 | 15 | 206 | 39 | 37 | 67 | 75 | 0.533 | 1.250 |
| `trialdiv` | 365 | 370 | 597 | 603 | 354 | 359 | 360 | 604 | 1.031 | 1.014 |
| `reduce` | 56 | 57 | 251 | 61 | 239 | 71 | 235 | 482 | 0.918 | 1.018 |
| `bytes` | 26 | 26 | 41 | 27 | 35 | 31 | 36 | 986 | 0.963 | 1.000 |
| `lz` | 529 | 786 | 649 | 657 | 639 | 643 | 791 | 730 | 0.828 | 1.486 |
| `json` | 458 | 517 | 668 | 485 | 482 | 453 | 553 | 904 | 1.011 | 1.129 |
| `hashmap` | 490 | 501 | 468 | 467 | 476 | 470 | 479 | 579 | 1.049 | 1.022 |
| `rays` | 299 | 303 | 343 | 299 | 353 | 321 | 373 | 341 | 1.000 | 1.013 |
| `sha256` | 384 | 386 | 415 | 393 | 409 | 433 | 421 | 502 | 0.977 | 1.005 |
| `vm` | 861 | 895 | 1157 | 1164 | 982 | 985 | 1017 | 1264 | 0.877 | 1.039 |
| `paths` | 403 | 382 | 661 | 634 | 644 | 631 | 671 | 715 | 0.639 | 0.948 |
| `words` | 562 | 587 | 566 | 564 | 553 | 550 | 617 | 722 | 1.022 | 1.044 |
| `blur` | 54 | 53 | 573 | 160 | 189 | 135 | 197 | 792 | 0.400 | 0.981 |
| `fft` | 158 | 163 | 168 | 161 | 159 | 156 | 183 | 197 | 1.013 | 1.032 |
| `lu` | 203 | 194 | 299 | 192 | 207 | 186 | 208 | 292 | 1.091 | 0.956 |
| `edit` | 389 | 974 | 679 | 675 | 486 | 424 | 972 | 1081 | 0.917 | 2.504 |
| `queens` | 325 | 320 | 319 | 279 | 330 | 303 | 351 | 346 | 1.165 | 0.985 |
| `treap` | 761 | 757 | 709 | 791 | 714 | 735 | 795 | 784 | 1.073 | 0.995 |
| `life` | 30 | 31 | 564 | 505 | 519 | 507 | 516 | 535 | 0.059 | 1.033 |
| `bigint` | 267 | 268 | 286 | 284 | 265 | 261 | 262 | 294 | 1.023 | 1.004 |
| `huffman` | 589 | 666 | 584 | 621 | 591 | 579 | 582 | 672 | 1.017 | 1.131 |
| `base64` | 444 | 449 | 591 | 498 | 504 | 458 | 581 | 854 | 0.969 | 1.011 |
| `sudoku` | 270 | 310 | 563 | 332 | 570 | 364 | 552 | 606 | 0.813 | 1.148 |
| `raster` | 180 | 367 | 408 | 352 | 391 | 247 | 423 | 715 | 0.729 | 2.039 |
| `kmeans` | 390 | 387 | 446 | 397 | 464 | 411 | 414 | 1427 | 0.982 | 0.992 |
| `regex` | 360 | 351 | 424 | 374 | 403 | 379 | 510 | 579 | 0.963 | 0.975 |
| `noise` | 99 | 114 | 228 | 173 | 152 | 133 | 165 | 218 | 0.744 | 1.152 |
| `utf8` | 134 | 128 | 147 | 125 | 140 | 130 | 171 | 198 | 1.072 | 0.955 |
| `dct` | 99 | 321 | 286 | 173 | 202 | 100 | 173 | 558 | 0.990 | 3.242 |
| `lexer` | 391 | 424 | 459 | 470 | 440 | 409 | 485 | 502 | 0.956 | 1.084 |
| `knapsack` | 29 | 183 | 149 | 187 | 111 | 111 | 105 | 260 | 0.276 | 6.310 |
| `bvh` | 441 | 477 | 488 | 503 | 440 | 462 | 491 | 977 | 1.002 | 1.082 |
| `radix` | 1216 | 1198 | 1267 | 1205 | 1186 | 1220 | 1159 | 1143 | 1.064 | 0.985 |
| `floyd` | 158 | 938 | 927 | 254 | 655 | 457 | 521 | 725 | 0.622 | 5.937 |
| `stencil` | 612 | 584 | 1032 | 618 | 655 | 611 | 636 | 1690 | 1.002 | 0.954 |
| `adpcm` | 355 | 411 | 540 | 501 | 364 | 360 | 407 | 402 | 0.986 | 1.158 |
| `aes` | 445 | 443 | 445 | 440 | 508 | 494 | 511 | 500 | 1.011 | 0.996 |
| `expr` | 312 | 375 | 360 | 358 | 358 | 395 | 372 | 332 | 0.940 | 1.202 |
| `crc` | 316 | 327 | 390 | 387 | 448 | 450 | 451 | 546 | 0.817 | 1.035 |
| `median` | 36 | 40 | 738 | 43 | 61 | 44 | 61 | 829 | 0.837 | 1.111 |
| `btree` | 644 | 660 | 854 | 840 | 832 | 858 | 881 | 874 | 0.774 | 1.025 |
| `csv` | 341 | 371 | 383 | 336 | 379 | 358 | 376 | 505 | 1.015 | 1.088 |
| `fannkuch` | 312 | 336 | 357 | 320 | 340 | 356 | 317 | 376 | 0.984 | 1.077 |
| `trie` | 276 | 288 | 294 | 313 | 305 | 296 | 419 | 379 | 0.939 | 1.043 |
| `hull` | 328 | 351 | 395 | 398 | 339 | 437 | 402 | 436 | 0.968 | 1.070 |
| `suffix` | 266 | 319 | 315 | 300 | 283 | 295 | 309 | 374 | 0.940 | 1.199 |
| `filter` | 160 | 164 | 268 | 225 | 258 | 171 | 209 | 321 | 0.936 | 1.025 |
| `poker` | 351 | 567 | 640 | 346 | 434 | 410 | 478 | 720 | 1.014 | 1.615 |
| `coder` | 214 | 231 | 226 | 248 | 232 | 230 | 238 | 406 | 0.947 | 1.079 |
| `wrap` | 160 | 301 | 177 | 177 | 190 | 160 | 157 | 230 | 1.019 | 1.881 |
| `reversi` | 247 | 258 | 399 | 258 | 261 | 246 | 268 | 451 | 1.004 | 1.045 |
| `cloth` | 661 | 661 | 730 | 727 | 681 | 720 | 698 | 738 | 0.971 | 1.000 |
| `resize` | 74 | 77 | 200 | 180 | 151 | 107 | 154 | 248 | 0.692 | 1.041 |
| `skin` | 86 | 90 | 112 | 130 | 163 | 176 | 164 | 248 | 0.768 | 1.047 |
| `chacha` | 294 | 298 | 428 | 270 | 243 | 232 | 244 | 336 | 1.267 | 1.014 |
| `varint` | 589 | 673 | 613 | 596 | 603 | 609 | 636 | 836 | 0.988 | 1.143 |
| `sparse` | 274 | 267 | 270 | 258 | 253 | 284 | 328 | 446 | 1.083 | 0.974 |
| `merge` | 712 | 703 | 739 | 754 | 855 | 848 | 720 | 803 | 0.989 | 0.987 |
| `label` | 262 | 277 | 336 | 293 | 291 | 295 | 276 | 704 | 0.949 | 1.057 |
| `digits` | 458 | 466 | 432 | 417 | 456 | 458 | 438 | 540 | 1.098 | 1.017 |
| `yuv` | 117 | 123 | 406 | 370 | 405 | 214 | 396 | 688 | 0.547 | 1.051 |

## Largest observed safety ratios

| Program | Release (ms) | Safe (ms) | Safe / release |
|---|---:|---:|---:|
| `imix` | 82 | 522 | 6.366 |
| `knapsack` | 29 | 183 | 6.310 |
| `floyd` | 158 | 938 | 5.937 |
| `dct` | 99 | 321 | 3.242 |
| `edit` | 389 | 974 | 2.504 |
| `raster` | 180 | 367 | 2.039 |
| `wrap` | 160 | 301 | 1.881 |
| `fib` | 962 | 1556 | 1.617 |
| `poker` | 351 | 567 | 1.615 |
| `lz` | 529 | 786 | 1.486 |

The full command was `python3 bench/codegen-benchmark/run.py --cpu 2 --runs 5` in the
container described above. The raw runner output and the hash of the compiler were retained for
this campaign. This measurement predates later changes to master.

## Individual program updates

Each program update is a separate, complete comparison, with its own revision, host and tools. It does not replace the historical complete run or its aggregates. Times are the best of the recorded runs after an excluded warmup; close ratios need repeated measurements. Full configuration, hashes, outputs and all warmup and timing samples are kept in the measurement database. Do not compare programs across runs. [Measurement database](updates.json).

**csv**

Release: 336.087 ms; safe: 366.380 ms; fastest reference: gcc-O3-v3, 335.533 ms. Release / reference: 1.002; safe / release: 1.090.

Revision `3b778d903c63`; 2027-01-02T11:47:33.842065+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `f4cb6e8abf94`.

**digits**

Release: 458.213 ms; safe: 478.445 ms; fastest reference: gcc-O2, 445.356 ms. Release / reference: 1.029; safe / release: 1.044.

Revision `cf1dc2d8a7e7`; 2027-01-02T08:35:45.607664+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev (cf1dc2d8a7, 2027-01-02); gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `682badfe71bf`.

**hashmap**

Release: 542.265 ms; safe: 569.543 ms; fastest reference: gcc-O3-v3, 535.147 ms. Release / reference: 1.013; safe / release: 1.050.

Revision `3b778d903c63`; 2027-01-02T11:47:33.842065+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `7a86f7a9a535`.

**imix**

Release: 92.399 ms; safe: 561.972 ms; fastest reference: gcc-O3-v3, 97.719 ms. Release / reference: 0.946; safe / release: 6.082.

Revision `cf1dc2d8a7e7`; 2027-01-02T08:35:45.607664+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev (cf1dc2d8a7, 2027-01-02); gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `9bf4e73fb203`.

**json**

Release: 456.794 ms; safe: 524.311 ms; fastest reference: clang-O3-v3, 459.442 ms. Release / reference: 0.994; safe / release: 1.148.

Revision `3ea3d79e3c2a`; 2027-01-02T11:15:54.344071+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `960c6d72d7df`.

**lexer**

Release: 396.310 ms; safe: 431.274 ms; fastest reference: clang-O3-v3, 427.081 ms. Release / reference: 0.928; safe / release: 1.088.

Revision `3b778d903c63`; 2027-01-02T11:47:33.842065+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `23bcb825b712`.

**lz**

Release: 521.683 ms; safe: 768.114 ms; fastest reference: clang-O2, 629.121 ms. Release / reference: 0.829; safe / release: 1.472.

Revision `3ea3d79e3c2a`; 2027-01-02T11:15:54.344071+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `63cec39a321e`.

**nbody**

Release: 641.346 ms; safe: 838.743 ms; fastest reference: clang-O3-v3, 634.924 ms. Release / reference: 1.010; safe / release: 1.308.

Revision `cf1dc2d8a7e7`; 2027-01-02T08:35:45.607664+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev (cf1dc2d8a7, 2027-01-02); gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `af3398be3f28`.

**queens**

Release: 355.774 ms; safe: 341.485 ms; fastest reference: gcc-O3-v3, 311.296 ms. Release / reference: 1.143; safe / release: 0.960.

Revision `cf1dc2d8a7e7`; 2027-01-02T08:35:45.607664+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev (cf1dc2d8a7, 2027-01-02); gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `1a4e1136172f`.

**radix**

Release: 1207.059 ms; safe: 1221.528 ms; fastest reference: clang-O2, 1229.733 ms. Release / reference: 0.982; safe / release: 1.012.

Revision `3b778d903c63`; 2027-01-02T11:47:33.842065+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `aacdac74f91e`.

**utf8**

Release: 137.393 ms; safe: 136.614 ms; fastest reference: gcc-O3-v3, 127.011 ms. Release / reference: 1.082; safe / release: 0.994.

Revision `3ea3d79e3c2a`; 2027-01-02T11:15:54.344071+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `2b5e86c98651`.

**varint**

Release: 593.381 ms; safe: 659.974 ms; fastest reference: gcc-O3-v3, 608.046 ms. Release / reference: 0.976; safe / release: 1.112.

Revision `3ea3d79e3c2a`; 2027-01-02T11:15:54.344071+00:00; Linux-6.18.64-x86_64-with-glibc2.41 / INTEL(R) XEON(R) PLATINUM 8573C / CPU 2; swc: Swag compiler 0.1.1203-dev; gcc: gcc (Debian 14.2.0-19) 14.2.0; clang: clang version 19.1.7 (/home/runner/work/llvm-project/llvm-project/clang cd708029e0b2869e80abe31ddb175f7c35361f90); rustc: rustc 1.85.1 (4eb161250 2025-03-15); go: go version go1.24.4 linux/amd64; record `b9ff322a1f86`.
