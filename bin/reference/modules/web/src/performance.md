# Measured, not claimed

Swag is judged here on two things an agent loop depends on: how long the compiler takes to answer,
and how fast the program it produces runs. Every figure below was measured on one machine, with the
reference compilers installed beside `swc-cpp`, and the programs and the method are given so you can
repeat it. Where Swag is slower, the table says so.

> NOTE:
> These figures are those of `swc-cpp`, the compiler in C++ that `swc` replaces. They are not measured again with `swc` yet.

## The machine and the method

| Item | Value |
|---|---|
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64 |
| `swc-cpp` | 0.1.1185, Release build with GCC 14.2 |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.97.0, Go 1.24.7 |
| Runs | Best of 3 for compile times, best of 5 for programs, one process at a time |
| Correctness | Every program of a kernel prints the same checksum. Only the floating-point checksum of n-body differs in its last digits, between compilers and not only for Swag |

Kernels are the same algorithm written once per language, with plain loops and fixed-size global
data. Swag is built in its `release` configuration. gcc and clang appear at `-O2` and at
`-O3 -march=x86-64-v3`, rustc at `-C opt-level=3`, and Go with its default build.

## Compile time

The edit-and-rebuild loop is dominated by how long the compiler takes on a project of ordinary size.
This test builds one file of 4,000 independent functions, each a small loop of integer arithmetic,
none of them inlined, then links an executable that calls all of them.

| Compiler | Time |
|---|---:|
| Go 1.24 `go build` | 1.32 s |
| **`swc-cpp` devmode** | **1.95 s** |
| rustc `-C opt-level=0` | 2.29 s |
| **`swc-cpp` release** | **2.80 s** |
| gcc `-O0` | 3.13 s |
| rustc `-O` | 4.72 s |
| clang `-O2` | 6.31 s |
| gcc `-O2` | 15.77 s |

With its optimizer on, `swc-cpp` release is faster than rustc `-O`, clang `-O2` and gcc `-O2`, by a factor
of 1.7, 2.3 and 5.6. Go builds the same file faster still, and the unoptimized builds of rustc and gcc
sit between `swc-cpp` devmode and `swc-cpp` release.

Small programs have a fixed cost. The n-body and Mandelbrot kernels below build in about 0.15 to 0.2 s
with `swc-cpp`, where gcc needs 45 to 70 ms, clang 75 to 105 ms and rustc 120 to 150 ms. That cost includes the
runtime that every Swag module compiles with. Once built, an unchanged module rebuilds in about 4 ms.

Scripts skip the link step: `swc-cpp hello.swgs` compiles into memory and runs through the JIT in about
130 ms. The first script or module that imports `core` also builds the standard module, which took
about 11 s here, and the result is cached for every later run.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | 541 | 544 | 536 | 630 | 526 | **476** | 963 |
| Matrix multiply, 1024x1024 f32 | 832 | 184 | **167** | 171 | 169 | 181 | 815 |
| Sieve of Eratosthenes, 100M | 998 | 1019 | 904 | 1161 | 1113 | **855** | 940 |
| Collatz, 6M starts | 1827 | 1812 | 1793 | **1222** | 1268 | 1311 | 1762 |
| Mandelbrot, 2400x2400 | 690 | 737 | 783 | 727 | **673** | 725 | 755 |

A second set of kernels covers other shapes. The fastest result of each row is in bold.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| Spectral norm | 514 | 524 | 564 | **509** | 514 | 516 | 531 |
| Quicksort | 1255 | 1258 | 1137 | **1098** | 1226 | 1203 | 1284 |
| FNV-1a hash | 1249 | 1262 | 1245 | 1240 | 1217 | **1084** | 1227 |
| Matrix multiply, transposed | 890 | **741** | 777 | 756 | 1455 | 780 | 1125 |
| Trial division | 441 | 427 | 432 | 274 | **266** | 270 | 446 |
| Recursive Fibonacci | 1494 | 552 | **501** | 1005 | 1031 | 948 | 1495 |
| saxpy | 1548 | 646 | 1391 | 628 | 652 | **609** | 1852 |
| Matrix multiply, rows as slices | 803 | 269 | **152** | 186 | 175 | 179 | 549 |
| Vector structs passed by value | 953 | **12** | 112 | 28 | 27 | 56 | 68 |

Swag's generated code is level with gcc `-O2` on N-body, the sieve, spectral norm, quicksort, FNV-1a
and Mandelbrot, and it is the second fastest on Mandelbrot and spectral norm. It is behind on the
rest, and the gaps are large on a few shapes:

- **Small structs passed by value** are the largest gap: 953 ms against 12 to 68 ms. The Micro IR shows the
  three-float values copied through stack temporaries and f32 lanes moving through integer registers.
- **Matrix multiply** with a flat index is 4.5 to 5 times slower than every C and Rust compiler, and level
  with Go. With rows passed as slices it is 3 to 5 times slower, and `saxpy` is 2.4 times slower than
  rustc. These are loop shapes the optimizer does not yet vectorize or schedule as well.
- **Recursive Fibonacci** is 1.5 times slower than clang and 2.7 times slower than gcc. **Collatz** is
  about 1.5 times slower than clang and rustc, and **trial division** 1.6 times slower than clang and rustc.
- **Scalar floating-point loops** such as N-body and the transposed matrix multiply are 13 to 20 percent behind
  the best compiler.

None of these is a property of the language. Each is recorded with its evidence in the
[optimization backlog](https://github.com/swag-lang/swc/blob/master/src/backlog/compiler.optimization.md),
entries 166 to 172.

## Reproduce it

The kernels, in C, Rust, Go and Swag, the runner that builds and times them all, and the generator for
the compile-time test are in
[`bench/codegen-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/codegen-benchmark).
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

The repository also carries harnesses that compare whole subsystems with established libraries:
[`bench/pdf-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/pdf-benchmark) against PDFium,
[`tools/crypto-benchmark`](https://github.com/swag-lang/swc/tree/master/tools/crypto-benchmark) against
OpenSSL and ISA-L, and
[`bench/serialization-benchmark`](https://github.com/swag-lang/swc/tree/master/bench/serialization-benchmark)
against Protobuf and FlatBuffers.
