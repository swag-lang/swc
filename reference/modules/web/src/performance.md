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
| `swc` | 0.1.1203 in development, commit `6711aa4254`, not a published release |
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
| **`swc` release, one function changed** | **0.08 s** |
| **`swc` release** | **0.11 s** |
| **`swc` devmode** | **0.15 s** |
| Go `go build` | 1.13 s |
| rustc `-C opt-level=0` | 1.91 s |
| gcc `-O0` | 2.27 s |
| rustc `-O` | 3.38 s |
| clang `-O2` | 5.82 s |
| gcc `-O2` | 13.26 s |

`swc` uses the four cores for this one file. On one thread (`-j 1`) its `release` build takes
0.17 s. The Go time does not include the build of the standard library, which was done before.

`swc` keeps the code of the functions that it built, and uses it again for those that did not
change. The first line measures that. All the other builds start without this code.

Small programs build in 11 to 13 ms: the n-body and Mandelbrot kernels below take that with `swc`, where
gcc needs 45 to 70 ms, clang 74 to 104 ms and rustc 82 to 136 ms.

Scripts skip the link step: `swc hello.swgs` compiles into memory and runs through the JIT in about
60 ms the first time, and a script that imports `core` in about 120 ms. `swc` keeps the code of a
script that ran, so the next run takes 3 to 4 ms.

## Speed of the generated code

Lower is better. Each cell is the wall time of the whole process, in milliseconds, pinned to one core.
The fastest result of each row is in bold. Two results less than 4 percent apart are the same one. The host is
a shared cloud machine: timings on it move by several percent from one run to the next, and by 15 percent or
more for some rows.

Each turn of a repeated loop depends on the turns before it, and each call of `fib` has its own arguments, so
that no compiler can skip the work or reuse a result.

| Kernel | Swag | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|---:|
| N-body, 10M steps | **312** | 445 | 398 | 433 | 367 | 373 | 734 |
| Matrix multiply, 1024x1024 f32 | **98** | 202 | 149 | 186 | 158 | 217 | 480 |
| Matrix multiply, transposed | **314** | 617 | 660 | 662 | 1177 | 674 | 845 |
| Matrix multiply, rows as slices | **119** | 229 | 182 | 201 | 176 | 226 | 452 |
| Sieve of Eratosthenes, 100M | **627** | 691 | 669 | 767 | 720 | 724 | 760 |
| Collatz, 6M starts | **726** | 1337 | 1298 | 1036 | 934 | 957 | 1401 |
| Mandelbrot, 2400x2400 | **162** | 542 | 582 | 519 | 515 | 494 | 527 |
| Recursive Fibonacci | **473** | 482 | 546 | 778 | 682 | 608 | 1060 |
| Spectral norm | **198** | 380 | 404 | 405 | 358 | 356 | 373 |
| saxpy | **59** | 572 | 1038 | 599 | 586 | 583 | 1794 |
| Complex rotation, split arrays | **64** | 102 | 224 | 77 | 85 | 94 | 409 |
| Integer mix over three arrays | **41** | 62 | 61 | 72 | 67 | 62 | 323 |
| Quicksort | **679** | 796 | 766 | 803 | 891 | 975 | 901 |
| FNV-1a hash | **757** | 861 | 863 | 920 | 937 | 771 | 950 |
| Vector structs passed by value | **8** | 11 | 88 | 21 | 21 | 35 | 40 |
| Trial division | 220 | 326 | 298 | 225 | 225 | **184** | 357 |
| Integer reductions | **28** | 143 | 36 | 116 | 36 | 117 | 247 |
| Byte arithmetic | **13** | 20 | 18 | 20 | 18 | 26 | 486 |

On 17 of the 18 kernels, Swag is the fastest or less than 4 percent from the fastest. It
is 20 percent behind on `trialdiv`.

## Programs

Kernels are small. The benchmark also has 57 programs that each do a job from end to end: codecs,
hashes, parsers, containers, images, sorts and simulations. As a geometric mean, Swag takes this
part of the time of the other compilers, 1.00 being the same time:

| Rows | gcc `-O2` | gcc `-O3` v3 | clang `-O2` | clang `-O3` v3 | rustc `-O` | Go |
|---|---:|---:|---:|---:|---:|---:|
| 18 kernels | 0.54 | 0.49 | 0.53 | 0.57 | 0.52 | 0.26 |
| 57 programs | 0.58 | 0.71 | 0.68 | 0.74 | 0.65 | 0.48 |

Of the 75 rows, Swag is at least 4 percent ahead of the best of the others on 53, less than 4 percent
from it on 15, and at least 4 percent behind on 7. It has the shortest time alone on 61 rows and shares
it on one, and another compiler has it on 13.

The 7 rows where it is at least 4 percent behind:

- **`trialdiv`**, 220 ms against 184 ms for rustc `-O`, 20 percent behind.
- **`sha256`**, 218 ms against 193 ms for gcc `-O3` v3, 13 percent behind.
- **`utf8`**, 72 ms against 66 ms for clang `-O3` v3, 9 percent behind.
- **`sudoku`**, 178 ms against 164 ms for gcc `-O3` v3, 9 percent behind.
- **`wrap`**, 85 ms against 79 ms for clang `-O3` v3, 8 percent behind.
- **`lexer`**, 220 ms against 207 ms for rustc `-O`, 6 percent behind.
- **`fannkuch`**, 156 ms against 150 ms for gcc `-O3` v3, 4 percent behind.

Several of these programs also served to find weaknesses in `swc` and to correct them, which favors
it. Several optimizations of `swc` currently apply to only one program of this benchmark,
so a lead on such a program should be read with caution: `edit`, `btree`, `bigint`, `base64` and `kmeans`. For
each of them, one independent variant of the program did not trigger them.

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
