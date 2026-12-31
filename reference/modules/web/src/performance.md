# Measured, not claimed

Swag is judged here on two things an agent loop depends on: how long the compiler takes to answer,
and how fast the program it produces runs. Every figure below was measured on one machine, with the
reference compilers installed beside `swc`, and the programs and the method are given so you can
repeat it. Where Swag is slower, this page says so.

## The machine and the method

| Item | Value |
|---|---|
| Host | Intel Xeon at 2.10 GHz, 4 virtual cores, 15 GB, Linux x86-64, shared cloud machine |
| Date | December 31, 2026 |
| `swc` | 0.1.1203 in development, commit `cb844e9242`, not a published release |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.100.1, Go 1.27.5 |
| Runs | Best of 3 for compile times. For programs, best of 9, builds alternated, pinned to one core |
| Correctness | Each program prints a checksum, which the runner shows beside the one of gcc |

Kernels and programs are the same algorithm written once per language, with plain loops and
fixed-size global data. Swag is built in its `release` configuration. `swc` writes code for
x86-64-v3, with 32-byte vectors and fused products. gcc and clang appear at `-O2`, for any x86-64
processor, and at `-O3 -march=x86-64-v3`, with the same instructions as `swc`. rustc is at
`-C opt-level=3`, and Go has its default build.

All figures come from one measurement. The compile times were measured right after the programs, on the
same revision and host. The
[full report](https://github.com/swag-lang/swc/blob/master/bench/codegen-benchmark/reports/results.md)
gives each row against the best of the others.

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

`swc` keeps the code of the functions that it built, and uses it again for those that did not
change. The first line measures that. All the other builds start without this code.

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

On 12 of the 13 significant kernels, Swag is the fastest or less than 4 percent from the fastest. It is
16 percent behind on `fnv`.

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc`
computes the result while it compiles.

## Programs

Kernels are small. The benchmark also has 57 programs that each do a job from end to end: codecs,
hashes, parsers, containers, images, sorts and simulations. As a geometric mean, Swag takes this
part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 13 kernels | 0.52 | 0.42 | 0.52 | 0.50 | 0.48 | 0.35 |
| 57 programs | 0.61 | 0.73 | 0.68 | 0.75 | 0.67 | 0.48 |

Of the 70 significant rows, Swag is at least 4 percent ahead of the best of the others on 50, within
4 percent of it on 9, and at least 4 percent behind on 11. With the five marked rows, it has the
shortest time on 60 of the 75 rows, and another compiler has it on 15.

The 11 rows where it is at least 4 percent behind:

- **`fnv`**, 921 ms against 792 ms for rustc `-O`, 16 percent behind.
- **`bvh`**, 245 ms against 211 ms for clang `-O2`, 16 percent behind.
- **`adpcm`**, 205 ms against 180 ms for clang `-O3` v3, 14 percent behind.
- **`lexer`**, 236 ms against 208 ms for rustc `-O`, 13 percent behind.
- **`cloth`**, 355 ms against 328 ms for clang `-O2`, 8 percent behind.
- **`aes`**, 257 ms against 238 ms for clang `-O3` v3, 8 percent behind.
- **`chacha`**, 128 ms against 120 ms for rustc `-O`, 7 percent behind.
- **`json`**, 241 ms against 229 ms for clang `-O2`, 5 percent behind.
- **`wrap`**, 85 ms against 81 ms for rustc `-O`, 5 percent behind.
- **`utf8`**, 72 ms against 69 ms for clang `-O3` v3, 4 percent behind.
- **`coder`**, 124 ms against 119 ms for gcc `-O2`, 4 percent behind.

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors
it. What remains to do is in the
[compiler backlog](https://github.com/swag-lang/swc/blob/master/backlog/std.compiler.md), entry 012.

## Reproduce it

The kernels and programs, in C, Rust, Go and Swag, the runner that builds and times them all, and
the generator for the compile-time test are in
[`bench/codegen-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/codegen-benchmark):

```text
python3 bench/codegen-benchmark/run.py --cpu 2 --runs 9
```

The build commands are the ordinary ones:

```text
swc build -w bench -m nbody -bc release
gcc -O2 -o nbody nbody.c -lm
clang -O3 -march=x86-64-v3 -o nbody nbody.c -lm
rustc -C opt-level=3 -o nbody nbody.rs
go build -o nbody nbody.go
```

Absolute times depend on the host. Read the ratios, and treat any result as valid only on the hardware,
compiler versions and inputs recorded above.

Other harnesses compare whole subsystems with established libraries:
[`bench/pdf-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/pdf-benchmark) against PDFium,
[`bench/serialization-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/serialization-benchmark)
against Protobuf and FlatBuffers. Each benchmark of
[`bench/`](https://github.com/swag-lang/swc/tree/master/bench) keeps its last results, with the version of `swc`
that gave them.
