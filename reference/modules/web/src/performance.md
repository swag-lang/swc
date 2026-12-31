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
| `swc` | 0.1.1203 in development, commit `0bebfd7a4f`, not a published release |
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
| **`swc` devmode** | **0.17 s** |
| Go `go build` | 1.09 s |
| rustc `-C opt-level=0` | 1.92 s |
| gcc `-O0` | 2.31 s |
| rustc `-O` | 3.58 s |
| clang `-O2` | 5.50 s |
| gcc `-O2` | 14.38 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.17 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not
change. The first line measures that. All the other builds start without this code.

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

On 15 of the 18 kernels, Swag is the fastest or less than 4 percent from the fastest. It
is 6 percent behind on `matmul`, 5 percent behind on `matmulT` and 21 percent behind on `sieve`.

## Programs

Kernels are small. The benchmark also has 57 programs that each do a job from end to end: codecs,
hashes, parsers, containers, images, sorts and simulations. As a geometric mean, Swag takes this
part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.77 | 0.71 | 0.77 | 0.82 | 0.74 | 0.37 |
| 57 programs | 0.64 | 0.77 | 0.73 | 0.80 | 0.71 | 0.52 |

Of the 75 rows, Swag is at least 4 percent ahead of the best of the others on 37, less than 4 percent
from it on 31, and at least 4 percent behind on 7. It has the shortest time alone on 52 rows and shares
it on none, and another compiler has it on 23.

The 7 rows where it is at least 4 percent behind:

- **`chacha`**, 185 ms against 143 ms for clang `-O3` v3, 29 percent behind.
- **`sieve`**, 1349 ms against 1117 ms for clang `-O3` v3, 21 percent behind.
- **`treap`**, 391 ms against 355 ms for gcc `-O2`, 10 percent behind.
- **`sparse`**, 170 ms against 159 ms for clang `-O2`, 7 percent behind.
- **`matmul`**, 171 ms against 161 ms for gcc `-O3` v3, 6 percent behind.
- **`lexer`**, 234 ms against 223 ms for rustc `-O`, 5 percent behind.
- **`matmulT`**, 717 ms against 684 ms for gcc `-O3` v3, 5 percent behind.

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors it.
The optimizations that only programs of this benchmark reached were removed from `swc` before this
measurement.

What remains to do is in the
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
