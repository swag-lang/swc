# Measured, not claimed

Swag is judged here on two things an agent loop depends on: how long the compiler takes to answer,
and how fast the program it produces runs. Every figure below was measured on one machine, with the
reference compilers installed beside `swc`, and the programs and the method are given so you can
repeat it. Where Swag is slower, this page says so.

## The machine and the method

| Item | Value |
|---|---|
| Host | Intel Xeon at 2.3 GHz, 4 virtual cores, 15 GB, Linux x86-64 |
| Date | December 2026 |
| `swc` | 0.1.1202 in development, not the published release. The rows come from several commits |
| Reference compilers | gcc 13.3.0, clang 18.1.3, rustc 1.97.0, Go 1.27.5 |
| Runs | Best of 3 for compile times. For programs, best of two passes of 5, one process at a time; rows measured again have from 2 to 28 runs |
| Correctness | Each program prints a checksum, which the runner shows beside the one of gcc |

Kernels and programs are the same algorithm written once per language, with plain loops and
fixed-size global data. Swag is built in its `release` configuration. `swc` writes code for
x86-64-v3, with 32-byte vectors and fused products. gcc and clang appear at `-O2`, for any x86-64
processor, and at `-O3 -march=x86-64-v3`, with the same instructions as `swc`. rustc is at
`-C opt-level=3`, and Go has its default build.

The rows were not all measured in one pass. The
[full report](https://github.com/swag-lang/swc/blob/master/bench/codegen-benchmark/reports/results.md)
gives the commit and the runs of each of them.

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

`swc` keeps the code of the functions that it built, and uses it again for those that did not
change. The first line measures that. All the other builds start without this code.

Small programs build in 7 to 10 ms: the n-body and Mandelbrot kernels below take that with `swc`,
where gcc needs 30 to 45 ms, clang 50 to 70 ms and rustc 60 to 80 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
30 ms the first time, and a script that imports `core` in about 60 ms. `swc` keeps the code of a
script that ran, so the next run takes 2 to 3 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one:
the passes differ by that much.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **308** | 396 | 391 | 446 | 388 | 345 | 675 |
| Matrix multiply, 1024x1024 f32 | **147** | 151 | 152 | 153 | 154 | 166 | 360 |
| Matrix multiply, transposed | **257** | 566 | 551 | 560 | 1079 | 559 | 646 |
| Matrix multiply, rows as slices | 147 | 157 | 154 | 153 | **146** | 160 | 361 |
| Sieve of Eratosthenes, 100M | **657** | 721 | 739 | 761 | 682 | 676 | 686 |
| Collatz, 6M starts | **742** | 1201 | 1251 | 904 | 913 | 969 | 1374 |
| Mandelbrot, 2400x2400 | **469** | 481 | 528 | 477 | 479 | 480 | 493 |
| Recursive Fibonacci, see below | 362 | **359** | **359** | 545 | 544 | 574 | 1091 |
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

On these 18 kernels Swag is the fastest, or less than 4 percent from the fastest.

The argument of the Fibonacci kernel is only known when it runs. With a constant one, `swc`
computes the result while it compiles.

## Programs

Kernels are small. The benchmark also has 57 programs that each do a job from end to end: codecs,
hashes, parsers, containers, images, sorts and simulations. As a geometric mean, Swag takes this
part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.61 | 0.56 | 0.61 | 0.64 | 0.60 | 0.29 |
| 57 programs | 0.63 | 0.77 | 0.73 | 0.80 | 0.71 | 0.52 |

Of the 75 kernels and programs, Swag has the best time on 56, equal ones included, and is within
3 percent of it on 17 more. It trails on the last two:

- **`sparse`**, a sparse matrix solver, 165 ms against 152 ms for clang `-O2`, 9 percent behind.
- **`vm`**, an interpreter, 466 ms against 450 ms for rustc `-O`, 4 percent behind.

The place of the code in the executable moves some programs more than the compiler does, so one
build does not settle the order of close rows. `cloth` and `bvh` also have two speeds with every
compiler measured. By its median, `bvh` takes 268 ms against 261 ms for clang `-O2`, although its
best time is ahead.

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors
it. The report gives the first times of some of them, where Swag was often behind. What remains
to do is in the
[compiler backlog](https://github.com/swag-lang/swc/blob/master/backlog/std.compiler.md), entry 012.

## Reproduce it

The kernels and programs, in C, Rust, Go and Swag, the runner that builds and times them all, and
the generator for the compile-time test are in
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
