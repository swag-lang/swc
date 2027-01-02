# Code generation benchmark

Compares the code `swc` generates with gcc, clang, rustc and Go on eighteen small kernels and
fifty-seven programs, and the compile times with the same compilers. Every one is the same
algorithm written once per language under `kernels/`, with plain loops and fixed-size global data.
Each kernel prints a checksum. The timing report shows the Swag and GCC checksums side by side.
To check the whole suite, run the following command on Linux after building the Release compiler.

```sh
python3 bench/codegen-benchmark/run.py --only verify
```

This runs each kernel once in Swag `release` and `safe` and with every reference compiler
on `PATH`. It exits with an error on a build or execution failure, missing output, or any difference
in the checksum fields. Whitespace between fields can vary. Use `--kernels nbody,rays` for a subset.

The Swag sources mark intentional modular arithmetic with `#wrap`, including random number
generation and rolling checksums. The same files run in both configurations.

The matrix, complex product and spectral kernels print eight decimal places. Three simulations
print rounded fixed-point checksums because fused multiply-add instructions can change the last
digits. Only the final output is scaled. Divide the printed integer by 100 for `nbody`, 10 for
`particles` and 10,000 for `rays` to recover the result in its original units.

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

Each turn of a repeated loop must depend on the turns before it, and each call of `fib` has its own
arguments, so that no compiler can skip the work or reuse a result.

A kernel is one loop that shows one part of the compiler. A program does a small job from end to end, as an
application would, and mixes calls, branches, tables and structs:

| Program | What it does |
| --- | --- |
| `lz` | Compresses 16 MB of text by searching for repeated bytes, expands it, and compares |
| `json` | Reads a 24 MB document with a recursive parser: strings, escapes, numbers |
| `hashmap` | Adds, finds and erases a million keys in an open table, with random accesses |
| `rays` | Draws balls with shadows and reflections: small f64 structs passed by value |
| `sha256` | Hashes 64 MB: rotations and additions of u32, with more live values than registers |
| `vm` | Interprets a program of fifteen operations: one large `switch` in a loop |
| `paths` | Finds the shortest paths over a grid of a million cells, with a binary heap |
| `words` | Cuts 8 MB of text into words, and sorts them without regard to case |
| `blur` | Blurs an RGBA picture of 1920 by 1080, and mixes it with the original |
| `fft` | Finds the frequencies of a million complex numbers, and goes back to the numbers |
| `lu` | Solves a thousand equations by elimination, with the largest pivot of each column |
| `edit` | Counts the changes between two texts of 14,000 letters: each number needs the one before |
| `queens` | Counts the ways to place 14 queens: a recursion on masks of bits |
| `treap` | Adds, finds and erases 200,000 keys in a balanced tree, with recursive functions |
| `life` | Plays 200 turns of the game of life on a grid of bytes: a sum of eight neighbours |
| `bigint` | Computes the factorial of 20,000 and its decimal digits: carries, and divisions by a constant |
| `huffman` | Finds the codes of the letters of 8 MB of text, writes them bit by bit, and reads them back |
| `base64` | Writes 24 MB as text and reads them back: a table lookup for each byte |
| `sudoku` | Fills grids from the cell with the fewest choices: a recursion on a struct of small arrays |
| `raster` | Draws triangles in a depth buffer, with a test of three edges for each pixel |
| `kmeans` | Sorts 200,000 points of eight f64 in sixteen groups, by distance |
| `regex` | Searches 4 MB of text for six patterns, with a recursive matcher that goes back |
| `noise` | Computes a height map of a million cells from six octaves of gradient noise |
| `utf8` | Reads 10 MB of text as letters, writes them as UTF-16, and goes back to UTF-8 |
| `dct` | Codes a picture by blocks of 8 by 8, as JPEG does: transform, division by a step, and back |
| `lexer` | Cuts 24 MB of source code into tokens: classes of letters, keywords, a table of names |
| `knapsack` | Fills a bag with the best of 1,500 items: a table updated from its end |
| `bvh` | Builds a tree of boxes over 20,000 balls, and follows 250,000 rays in it |
| `radix` | Sorts 4 million pairs of u32 by the bytes of their key, in four passes |
| `floyd` | Finds the shortest ways between all pairs of 900 places: a minimum of sums of s32 |
| `stencil` | Moves a wave over a grid of a million f32: a sum of four neighbours |
| `adpcm` | Codes 12 million samples of sound on four bits, and reads them back: each one needs the one before |
| `aes` | Encrypts 6 million blocks with AES-128, by lookups in four tables |
| `expr` | Computes a tree of 398 operations for 360,000 points, with a recursive `switch` |
| `crc` | Checks 12 times 32 MB with CRC-32, eight bytes at a time, by lookups in eight tables |
| `median` | Removes the noise of an image of 3 million bytes, 20 times: a network of `min` and `max` on nine neighbours |
| `btree` | Puts a million numbers in a B-tree whose nodes hold 31 keys, finds a million others, then goes through it |
| `csv` | Reads 600,000 lines of a table 8 times: fields between quotes, integers, decimal numbers, totals by name |
| `fannkuch` | Turns over the start of all the orders of ten numbers until the first one is in its place |
| `trie` | Puts 200,000 words in a tree with a branch per letter, looks for 1.6 million others, then goes through it |
| `hull` | Finds the polygon around 200,000 points, six times: a heap sort of pairs of f64, then a stack of corners |
| `suffix` | Sorts all the ends of a text of 200,000 letters by doubling their length, 12 times, with what they share |
| `filter` | Runs 12 million samples of sound through four filters that keep a state each, then bends the loud ones |
| `poker` | Deals 8 million hands of seven cards and finds the best five of each, with the bits of sets of ranks |
| `coder` | Packs 3 million letters bit by bit in a range that odds learnt on the way divide, then unpacks them |
| `wrap` | Breaks 300,000 words in lines so that the squares of their empty ends have the least sum, for 20 widths |
| `reversi` | Looks seven moves ahead on 24 boards of Reversi, whose stones are the bits of two u64 |
| `cloth` | Moves a sheet of 9,216 knots that 36,290 links hold, over a ball: each link reads what the ones before moved |
| `resize` | Makes an image larger 16 times: each byte mixes four others, with weights on 8 bits |
| `skin` | Moves 40,000 vertices and their normals with the matrices of four bones each, 150 times |
| `chacha` | Encrypts 1 MB with ChaCha20, 80 times: sums, exclusive ors and rotations of sixteen u32 |
| `varint` | Writes 2 million differences in groups of seven bits and reads them back, ten times |
| `sparse` | Solves four systems of 60,000 equations with conjugate gradients: a sparse matrix read by its columns |
| `merge` | Sorts a million items of 12 bytes by merging, four times |
| `label` | Cleans an image of a million points and finds the areas of a color, with trees of labels, 12 times |
| `digits` | Writes a million u64 in decimal, two digits at a time, and reads them back, six times |
| `yuv` | Turns an image of 1280x720 into brightness and halved colors, then back, 60 times |

Run from a Linux checkout, with a Release `swc`. This one command measures everything that
[the performance page](../../reference/modules/web/src/performance.md) reports:

```sh
python3 bench/codegen-benchmark/run.py --cpu 2 --runs 5
```

The `safe` column is the same Swag program with runtime safety, timed in the same run.
Each build runs once to warm it before timing; that output is checked and retained in the sample trace,
but its time is excluded. The measured runs alternate between builds, in an order reversed every other
turn, so that a slow moment reaches all of them alike. Each time is the best run. The measurement stops
if a build or run fails, output is missing, or any checksum field differs across builds or runs.

`--only code` or `--only compile` measures one half, and `--compiler` selects another `swc`, such as the
one of a release. `--kernels` selects a comma-separated subset. Swag is built with `-bc release`. gcc and clang
appear at `-O2` and at `-O3 -march=x86-64-v3`, rustc at `opt-level=3`, and Go with its default
build. Tools missing from `PATH` are skipped.

`compile_time.py` measures the compile times: the file of 4,000 functions that `gen_compile_test.py N DIR`
writes, two small kernels, and the start of a script. `--runs` and `--cpu` only apply to the kernels:
a compile time is the best of three runs on all the cores, except the line with `-j 1`.

Add `--samples /tmp/codegen-samples.json` to keep every execution and compilation time, in order,
along with the inputs, tool identities, affinity, outputs and failures. The path must be a new file
outside the checkout. The printed minima do not change. The file records missing tools: a run with
missing references does not establish parity with all of them. Hashing the inputs and executables
adds work between measurements, so compare distributions from runs made with the same option. The
trace is written when the runner ends, including when a handled error stops it.

For an incremental update, select the programs and record all references in the same run:

```sh
python3 bench/codegen-benchmark/run.py --only code --kernels nbody,imix --cpu 2 --runs 5 --samples /workspace/codegen-nbody-imix.json
python3 bench/codegen-benchmark/update_results.py /workspace/codegen-nbody-imix.json
python3 tools/tool.py docs safe --workspace reference --workspace-module web
```

The import requires a clean checkout, a successful trace with all references, a pinned CPU, matching
outputs, and the warmup and every requested sample for each build. It rejects compiler environment
overrides such as `GOFLAGS`, `RUSTFLAGS` and `CFLAGS`, so that the recorded reference options apply.
It appends records to `reports/updates.json`
and refreshes the separate individual-update sections of the reports. Each record keeps its revision,
date, host, CPU, compiler identities, flags, source and executable hashes, outputs and all samples.
The reports show the most recent record for each program, with provenance; the database retains the
earlier records. Regenerate the reference page after importing; commit its generated `site/performance.html`
with the database and reports. A row compares only builds from its own run. Different rows may use different revisions
or machines and must not be combined into an aggregate or presented as a complete campaign. The earlier
complete report and its limitations remain in place. Review and commit the database and reports together.

The argument of `fib` is only known when the program runs, so no compiler can compute the result while it compiles.
`swc` rewrites the recursion into a short computation, so its row no longer measures calls.

The [75-program report](reports/swag-75.html) compares Release and Safe with the fastest reference for each program.

The last results are in [reports/results.md](reports/results.md). Keep the host, compiler versions, CPU pinning and run count with any result you record. Absolute
times change from host to host, and only the ratios carry over.
