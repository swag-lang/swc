# Measured, not claimed

Swag is judged here on two things an agent loop depends on: how long the compiler takes to answer,
and how fast the program it produces runs. Every figure below was measured on one machine, with the
reference compilers installed beside `swc`, and the programs and the method are given so you can
repeat it. Where Swag is slower, the table says so.

## The machine and the method

| Item | Value |
|---|---|
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64 |
| Date | December 2026 |
| `swc` | 0.1.1200, the published release |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.97.0, Go 1.27.5 |
| Runs | Best of 3 for compile times, best of 5 for programs, one process at a time |
| Correctness | Each program prints a checksum, the same for every compiler up to the last printed digits of floating-point sums |

Release 0.1.1200 had a defect that could make some `release` code wrong, which 0.1.1201 corrects. The kernels
here print the expected checksums.

Kernels are the same algorithm written once per language, with plain loops and fixed-size global
data. Swag is built in its `release` configuration. gcc and clang appear at `-O2` and at
`-O3 -march=x86-64-v3`, rustc at `-C opt-level=3`, and Go with its default build.

## Compile time

The edit-and-rebuild loop is dominated by how long the compiler takes on a project of ordinary size.
This test builds one file of 4,000 independent functions, each a small loop of integer arithmetic,
none of them inlined, then links an executable that calls all of them.

| Compiler | Time |
|---|---:|
| **`swc` release** | **0.15 s** |
| **`swc` devmode** | **0.21 s** |
| Go `go build` | 1.11 s |
| rustc `-C opt-level=0` | 2.25 s |
| gcc `-O0` | 3.27 s |
| rustc `-O` | 4.13 s |
| clang `-O2` | 6.48 s |
| gcc `-O2` | 18.62 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.19 s. The Go time does not include the build of the standard library, which was done before.

Small programs build in about 10 ms: the n-body and Mandelbrot kernels below take that with
`swc`, where gcc needs 40 to 70 ms, clang 70 to 100 ms and rustc 80 to 110 ms. `swc` keeps no
compiled code between two builds, so these are full builds.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
50 ms the first time, and a script that imports `core` in about 100 ms. `swc` keeps the code of a
script that ran, so the next run takes a few milliseconds.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | 650 | 579 | 552 | 683 | 546 | **483** | 993 |
| Matrix multiply, 1024x1024 f32 | 161 | 198 | **140** | 175 | 167 | 192 | 511 |
| Matrix multiply, transposed | 812 | 743 | **729** | 751 | 1472 | 754 | 862 |
| Matrix multiply, rows as slices | 158 | 184 | **150** | 194 | 165 | 195 | 518 |
| Sieve of Eratosthenes, 100M | 1553 | 1600 | 1548 | 1549 | 1485 | **1474** | 1527 |
| Collatz, 6M starts | **1009** | 1783 | 1766 | 1235 | 1268 | 1304 | 2040 |
| Mandelbrot, 2400x2400 | 856 | 741 | 792 | 729 | **693** | 726 | 745 |
| Recursive Fibonacci, see below | 567 | **511** | **511** | 935 | 947 | 1003 | 1668 |
| Spectral norm | 550 | 528 | **523** | 531 | 533 | 528 | 577 |
| saxpy | 659 | **651** | 1410 | 680 | 681 | 667 | 1610 |
| Complex rotation, split arrays | **95** | 136 | 316 | 112 | 102 | 115 | 641 |
| Integer mix over three arrays | **52** | 88 | 60 | 69 | 68 | 69 | 382 |
| Quicksort | 1181 | 1153 | 1110 | 1114 | **1109** | 1251 | 1237 |
| FNV-1a hash | 1205 | 1217 | 1212 | 1201 | 1209 | **1046** | 1220 |
| Vector structs passed by value | **10** | 14 | 115 | 37 | 30 | 51 | 58 |
| Trial division | 276 | 442 | 442 | 269 | **265** | 269 | 445 |
| Integer reductions | **35** | 181 | 37 | 165 | 58 | 157 | 319 |
| Byte arithmetic | **15** | 26 | 19 | 22 | 20 | 25 | 715 |

On most of these kernels Swag is level with the C and Rust compilers or ahead of them. It trails on:

- **Mandelbrot**, 1.24 times the time of the best compiler.
- **N-body**, 1.35 times the time of rustc and 12 percent behind gcc `-O2`.
- **FNV-1a**, 15 percent behind rustc, and **transposed matrix multiply**, **matrix multiply** and
  **recursive Fibonacci**, 11 to 15 percent behind the best compiler.

The Fibonacci kernel asks for a constant argument, and `swc` computes that result while it compiles:
the program of the benchmark runs in 2 ms. The row above gives the same program with an argument
that is only known when it runs.

Kernels are small. On 13 programs written like real ones (codecs, hashes, parsers, containers,
images, matrices), `swc` `-bc release` took 0.98 times the time of clang `-O2` as a geometric mean,
with larger gaps on a JSON reader, a matrix times vector product and a UTF-8 decoder. That
measurement, and what remains to do, is in the
[compiler backlog](https://github.com/swag-lang/swc/blob/master/backlog/std.compiler.md), entry 012.

## Reproduce it

The kernels, in C, Rust, Go and Swag, the runner that builds and times them all, and the generator for
the compile-time test are in
[`bench/codegen-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/codegen-benchmark):

```text
python3 bench/codegen-benchmark/run.py --cpu 2 --runs 5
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
