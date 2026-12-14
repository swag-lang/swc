# Code generation benchmark

Compares the code `swc` generates with gcc, clang, rustc and Go on eighteen kernels, and the
compile time of `swc` with the same compilers on one generated file. Every kernel is the same
algorithm written once per language under `kernels/`, with plain loops and fixed-size global data.
Each kernel prints a checksum, which the script shows next to the reference's checksum so a wrong
result is visible.

| Kernel | What it exercises |
| --- | --- |
| `nbody` | Scalar f64 arithmetic, square root and division on a small struct array |
| `matmul` | Unit-stride f32 row update through flat indexing into global arrays |
| `matmulT` | Strict f32 dot-product reduction |
| `matmulS` | The same row update as `matmul`, through a function that takes slices |
| `sieve` | Strided byte stores, memory bound |
| `collatz` | Data-dependent branches on 64-bit integers |
| `mandel` | Branchy f64 loop |
| `fib` | Recursive calls |
| `spectral` | f64 loops calling a small function |
| `saxpy` | Unit-stride f32 update with a constant scalar over a 4 MB array |
| `cmul` | In-place f32 complex rotation over split real and imaginary arrays: two stores per iteration |
| `imix` | u32 elementwise multiply, add, shift, xor and subtract over three global arrays |
| `qsort` | Recursive partitioning of 10M u32 |
| `fnv` | A byte loop with a 64-bit multiply |
| `particles` | Small structs of three f32 passed and returned by value |
| `trialdiv` | 64-bit remainder by a runtime divisor |
| `reduce` | Wrapping s32 sum with signed and unsigned min and max reductions over two 64 KB arrays |
| `bytes` | u8 elementwise xor, add and subtract with an invariant key over three 16 KB arrays |

Run from a Linux checkout, with a Release `swc` that has `runtime` beside it:

```sh
python3 tools/benchmarks/codegen-benchmark/run.py --swc /absolute/path/to/swc --cpu 2 --runs 5
```

`--kernels` selects a comma-separated subset. Swag is built with `-bc release`. gcc and clang
appear at `-O2` and at `-O3 -march=x86-64-v3`, rustc at `opt-level=3`, and Go with its default
build. Tools missing from `PATH` are skipped.

`gen_compile_test.py N DIR` writes `gen.c`, `gen.rs`, `gen.go` and `gen.swg`, each with `N`
independent functions that are never inlined, for comparing compile time. Build `gen.swg` as the
`main.swg` of a workspace module.

Keep the host, compiler versions, CPU pinning and run count with any result you record. Absolute
times change from host to host, and only the ratios carry over.
