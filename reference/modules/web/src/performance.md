# Measured, not claimed

This page reports one complete comparison of `swc` compilation and the speed of its generated programs. The [full report](https://github.com/swag-lang/swc/blob/master/bench/codegen-benchmark/reports/results.md) contains every program, both Swag configurations and all reference times.

That historical run used the configuration names `release-safe` and `devmode`. The individual updates
below name the configurations used for each later run.

## The machine and the method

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

## Compile time

The test builds and links one file of 4,000 independent integer-loop functions. The first row measures an incremental rebuild with one function changed; the other builds start without kept code.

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

On one thread (`-j 1`), `swc release` took 0.306 s. The Go standard library was already built.


Small programs took 0.025 s (`nbody`) and 0.012 s (`mandel`) with `swc release`. The first run of the `hello` script took 0.160 s and later runs 0.009 s; a script importing `core` took 0.379 s first and 0.007 s on later runs.

## Speed of generated code

Each value is the best wall time in milliseconds of five whole-process runs on CPU 2, with build
order alternating. `release-safe` enabled runtime safety. GCC and Clang use `-O2` or
`-O3 -march=x86-64-v3`; Rust uses `-C opt-level=3`, and Go uses its default build. Swag emits
x86-64-v3 code. The algorithms and fixed-size inputs are available in the benchmark sources.

| Kernel | Release | Safe | GCC O2 | GCC O3 v3 | Clang O2 | Clang O3 v3 | Rust | Go |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | 719 | 978 | 947 | 884 | 1040 | 693 | 782 | 1655 |
| Matrix multiply, 1024x1024 f32 | 380 | 369 | 377 | 316 | 345 | 323 | 477 | 1455 |
| Matrix multiply, transposed | 1249 | 1308 | 1280 | 1261 | 1243 | 2430 | 1242 | 1732 |
| Matrix multiply, rows as slices | 369 | 368 | 442 | 313 | 423 | 383 | 443 | 1346 |
| Sieve of Eratosthenes, 100M | 1839 | 1856 | 1865 | 1794 | 1814 | 1775 | 1811 | 1711 |
| Collatz, 6M starts | 1676 | 1692 | 2715 | 2533 | 1968 | 1997 | 1956 | 3245 |
| Mandelbrot, 2400x2400 | 1098 | 966 | 1042 | 960 | 1051 | 946 | 1010 | 1064 |
| Recursive Fibonacci | 962 | 1556 | 1022 | 1003 | 1363 | 1361 | 1158 | 1965 |
| Spectral norm | 718 | 712 | 723 | 723 | 711 | 723 | 710 | 731 |
| saxpy | 998 | 969 | 954 | 1916 | 967 | 977 | 971 | 2110 |
| Complex rotation, split arrays | 117 | 116 | 147 | 423 | 151 | 130 | 158 | 765 |
| Integer mix over three arrays | 82 | 522 | 121 | 85 | 108 | 107 | 113 | 511 |
| Quicksort | 1528 | 1663 | 1559 | 1573 | 1542 | 1555 | 1717 | 1751 |
| FNV-1a hash | 1526 | 1493 | 1737 | 1741 | 1485 | 1471 | 1496 | 1750 |
| Vector structs passed by value | 8 | 10 | 15 | 206 | 39 | 37 | 67 | 75 |
| Trial division | 365 | 370 | 597 | 603 | 354 | 359 | 360 | 604 |
| Integer reductions | 56 | 57 | 251 | 61 | 239 | 71 | 235 | 482 |
| Byte arithmetic | 26 | 26 | 41 | 27 | 35 | 31 | 36 | 986 |

## Safety cost

The largest observed `release-safe / release` ratios are listed below. They do not isolate a particular check and are not a claim that the ratio is stable across machines.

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

## Reproduce it

From a Linux checkout with the release compiler built and all reference compilers on `PATH`:

```text
python3 bench/codegen-benchmark/run.py --cpu 2 --runs 5
```

The [benchmark README](https://github.com/swag-lang/swc/tree/master/bench/codegen-benchmark)
describes its workloads and exact flags. The run stops if a build fails or output fields differ.
Repeat comparable blocks and retain individual samples before claiming a small lead or regression.
Absolute times and ratios depend on the machine, toolchains and inputs.

## Individual program updates

Each program update is a separate, complete comparison, with its own revision, host and tools. It does not replace the historical complete run or its aggregates. Times are the best of the recorded runs after an excluded warmup; close ratios need repeated measurements. Full configuration, hashes, outputs and all warmup and timing samples are kept in the measurement database. Do not compare programs across runs. [Measurement database](https://github.com/swag-lang/swc/blob/master/bench/codegen-benchmark/reports/updates.json).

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
