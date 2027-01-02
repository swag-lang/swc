# Compiler Module Backlog

This file owns `swc`, the Swag compiler: the module `std/modules/compiler` and the program
`tools/compiler/swc`. Its design and its contracts are in
[docs/design/compiler/README.md](../docs/design/compiler/README.md).

### std.compiler.009 — Pass every module of the test workspace, and hold all native libraries

- Tags: #test #linux #build #compiler
- Evidence: `python3 tools/tool.py linux-tests workspace --build-cfg release` passes the 40 modules of
  `tests/workspace` on Linux.
- Evidence: a plain `swc test` of `runtime_context_dynamic_consumer` fails, and is not meant to pass. The test needs the
  path of a library that must be built first, `--dynamic-runtime-library=<path>`. `linux-tests workspace` and
  `linux-tests dynamic-library` build it and give the path.
- Decision of the owner: a library that a program loads itself shares the context of the program. The reference states
  it, and `runtime_context_dynamic_consumer` checks it.
- Evidence: a workspace never writes an interface, as its programs take the sources, so `--import-api-module` only finds
  one that `--export-api-dir` put in the output directory of the standard library.
- Evidence: the modules give the same results in `safe`, and under Wine 9 with the compiler for Windows.
- Evidence: a program for Windows holds COFF objects and archives of clang, and uses import libraries. Nothing has tried
  the static library of C of MSVC (`libcmt`, `libucrt`) yet, nor objects of `cl.exe`. An object that has thread-safe
  local statics or type information needs that library, and a machine without it gets the name of the missing symbol.
- Next: try the objects of `cl.exe` on Windows.
- Done when: `tests/workspace` passes on both systems, and a program holds an archive made by `cl.exe`.
- Related: platform.portability.003

### std.compiler.011 — Describe programs to a debugger

- Tags: #feature #validate #windows #build #compiler #tooling
- Evidence: with `--debug`, gdb shows the parameters, the locals, the blocks and the globals of a Linux program, in
  `safe` and in `release`. `winedbg` shows the same values from the `.pdb` under Wine 9. `lld-link` makes a `.pdb`
  with these records from a COFF object. Visual Studio has not opened one.
- Evidence: a debugger that changes a local variable changes a copy, and the program keeps its own value. A block of a
  `.pdb` is one part of the code, so a name can show in code that the optimizer moved between two parts of the block.
- Evidence: `llvm-readobj --codeview` stops on the lines of a COFF object, because it accepts one table of lines for
  each symbol and ours all refer to the section. The linkers accept them.
- Next: open a program in Visual Studio. Refer to the symbol of each function in the lines of an object.
- Done when: Visual Studio shows the variables of every type of the language.

### std.compiler.012 — Reach the speed of the best native compilers

- Tags: #optim #simd #compiler
- Evidence: with `-bc release`, on a loaded machine with interleaved runs, 21 small kernels (filters, codecs, hashes,
  searches, pixels) take, as a geometric mean, 0.59 times the time of clang 18 `-O2`, 0.88 times that of clang
  `-O3 -march=x86-64-v3`, and 0.98 times that of the best of clang and gcc with these options. The largest gaps with that
  clang are a search with three tests per byte (292 against 120 ms), Adler-32 (35 against 18), a DCT (30 against 18) and a
  running sum of floats (50 against 40).
- Evidence: the forty programs of `bench/codegen-benchmark` run within 5 percent of the best of gcc and clang at `-O3` for
  the same processor. The largest gap is `regex`, 199 against 190 ms. It executes 2,345 million instructions, and gcc
  2,445. A simulated predictor guesses 17.8 million branches wrong instead of 14.3, all the difference on the test
  `most >= least` before the second loop, which reads `least` from the stack. This was not seen with the counters of a
  processor. Moving the function by a few bytes changes the time by up to 5 percent.
- Evidence: on Linux x64, `least` now stays in a register. The extra push and pop replace two stack adjustments on
  33.73 million calls, including those that do not use `least`. The two comparisons avoid 17.66 million reads. Times
  remain close to the unchanged control, about 213 ms against 200 for Clang 19.1 at `-O3 -march=x86-64-v3`.
- Next: measure the misses of both comparisons on a machine with branch counters. Check the cost of the register save
  on the paths that skip both comparisons before changing the layout.
- Evidence: clang wins the search by a copy of its loop body four times, which a length known at compile time allows.
  Most real searches do not know theirs, and the copies would make every program larger.
- Evidence: the short sides of a loop, as in a decoder, all jump to the same end, where clang repeats it.
- Evidence: the copies of variables that go to a function by address stay, since nothing tells whether the function
  keeps the address. In swagvault, about 800 copies stayed for this reason.
- Evidence: short loops over a few elements and a `switch` over a short sequence that repeats, which jumps through a
  table, could be 1.5 times slower than a chain of comparisons. They were not measured again.
- Evidence: in `bench/video-benchmark`, the reloads of values from the stack take 3 to 10% of the samples, and the
  copies between registers 6 to 11%, depending on the stream. The arithmetic decoders and the transforms show no other
  waste above about 1%. The CPU side of `bench/render-benchmark` is mostly the decoding of JPEG, with the same reloads.
- Evidence: the automaton of `Parser.RegExp` was not measured with this compiler.
- Evidence: when `swc` builds itself on one thread, it executes 15.9 billion instructions. 10% save registers or make
  calls, and 0.4% copy to its place a value built on the stack. `list.add(T{...})` and `deref p = T{...}` do this: the
  copy reads together what several stores wrote, so the processor waits, at least 15 million times.
- Evidence: a test done twice, a truth value tested again and a mask tested after its operation take less than 0.2% of
  these instructions together.
- Evidence: the fields of a structure that has default values, that `list.add` receives, or that is a copy with a few
  changes are now written in the destination. A loop on `deref p = T{...}` takes 0.48 instead of 2.05 s. When `swc`
  builds `std/modules/net` on one thread, 100,403 wide loads read what narrower stores just wrote, instead of 289,160.
  One start of `swagvault` has 69,262 of them for 438 million instructions: little is left to gain there.
- Next: raise `MaxOnlySize` of the inliner from 400 to 1000. It removes 0.7% of these instructions and adds 0.15% to the
  size of `swc`. Times, applications and suites were not checked.
- Next: take the largest gap first, and add the transformation that closes it. Measure with the runs of the compilers
  interleaved: one measure on a loaded machine is wrong by up to 40%.
- Done when: each program of `bench/codegen-benchmark` runs within 10% of the time of the best C compiler, or an entry
  of this file explains the gap.

### std.compiler.013 — Compile the sources of a module in parallel

- Tags: #optim #concurrency #compiler
- Evidence: the driver reads, lexes and parses the sources of a module on `Core` jobs, with the same
  output for any number of workers. Its scaling was only measured on a loaded machine. In the semantic
  pass, threads share the judgments of the values and of the views. The bodies stay on one thread, and take the
  largest part: with four threads in safe, 3.1 of 4.2 s for `swagcapture` and 6.4 of 10.0 s for `swagscope`.
- Evidence: `swagscope` in safe lowers 78570 bodies, and most of them change little of what they share: 10 % add
  a type, 1 % a description of a type, 10 % a name, 13 % a function, 31 % a symbol, and 54 % some data. Those that add
  nothing but data are 63 % of the bodies, but take only 21 % of the time. So it is not enough to give the threads the
  bodies that are alone: the ones that add something must run beside the others too. `swagcapture` gives the same shares.
- Evidence: lowering the bodies takes 9.3 s of the 18.5 s of the semantic pass of `swagscope` in safe with one thread.
  The optimizer that follows is not in the way: its order lets four threads do four times the work of one, by a
  simulation on the size of the functions. In safe the processor time of a build is the same with 1, 2 and 4 threads
  (19.7, 19.3 and 18.6 s). In release it went from 24.4 to 29.7 s with two threads, on a loaded machine: to measure again.
- Evidence: what a body changes in the records that exist already matters more than what it adds. In `swagscope`, 21 %
  of the bodies settle a declaration or ask for a function that nothing used before, and they take 70 % of the time:
  25 % of the bodies and 73 % in `swagcapture`. The bodies that change nothing but data are two thirds, for 9 % of it.
- Evidence: settling itself, with the bodies that it needs at once, takes 25 % of the time of the bodies of `swagscope`
  and 22 % in `swagcapture`. The evaluations outside of it take 7 %. About 67 % is left for the plain work of the
  bodies, between two of these steps. So four threads can at best make the bodies twice as fast.
- Rejected: waves where a body that needs more than the shared tables stops, and is lowered again by one thread. The
  bodies that would stop take 70 % of the time.
- Plan: let a body wait for a declaration rather than stop. The threads read the tables while one of them, which holds a
  lock, settles what a body asks for. The tables must then grow without moving their records: many functions keep the
  address of a symbol, a type or a function. This part changes no output and can come first, one table at a time.
- Plan: the numbers would depend on the threads, so each body records what it asked for first. Once all the bodies are
  written, one thread gives the types, the symbols, the functions and the data their last numbers, in the order that one
  thread would have met them. The messages wait too, and come out in that order. What reads a number before the end,
  such as an evaluation that looks at the descriptions of the types, is the risk of this plan.
- Evidence: a trial gave the symbols, the functions, the types and the fields an allocator that reserves a range of
  addresses for each table, and asks for its memory as the table grows (`mmap` and `mprotect`, `VirtualAlloc` on
  Windows). Three generations were identical, and so was a release build of `swagcapture`. The time of one thread was not
  settled: the measures on a loaded machine vary more than the difference. Windows was not tried. It was not kept.
- Next: count the instructions of one thread with such an allocator, and keep it if they do not grow. Then measure
  the time that the threads would wait for the lock, from the steps that one thread records.
- Done when: the semantic pass of `std/modules/core` takes less than half the time with eight workers, and builds
  with 1 and 8 workers give identical files.

### std.compiler.017 — Finish the validation of the x64 JIT on Windows

- Tags: #bug #test #validate #windows #compiler
- Evidence: on Windows 11, the tests of the module pass in release and in `safe`, and the suites of
  `tests` give the same results as on Linux but for the points below.
- Evidence: the code of the JIT has no unwind table there (`RtlAddFunctionTable`), so no debugger or handler of the
  system can cross it.
- Evidence: `native/runtime/allocator.swg:672` does not hold on Windows, where the call stack that the allocator
  records is empty. `safety/value_borrow_allocator.swg` fails on both systems: the expected `safety_err_runtime` does
  not come.
- Evidence: a source that its `#global if` leaves out counts as passed, so the two systems cannot be compared by
  their totals.
- Evidence: `safety/value_borrow_allocator.swg` fails on both systems: the expected `safety_err_runtime` does
  not come.
- Next: find why a program for Windows records an empty call stack, then correct `value_borrow_allocator.swg`. Then
  let the suite count apart a source that its `#global if` leaves out.
- Done when: the same sources pass on both systems, and a debugger shows the callers of a function of the JIT.

### std.compiler.024 — Run long compile-time evaluations as machine code

- Tags: #optim #safety #startup #compiler
- Evidence: most of the 1261 evaluations of the semantic pass of `core` run a few instructions, and four run
  millions. The P-256 table alone charges 38 million, after the fusion of instructions. The interpreter
  spends about 3 ns on each, and a third of that finds the next one, so fusing more brings little.
- Evidence: `swagscope` makes 20500 evaluations, and most take less than 1 ms. The longest are
  the `#run` of sky.builtin.swg and of localization.swg. The first one runs as machine code, because it calls `getpid`:
  it waits for the bodies of the 13100 functions that its data leads to, then for their machine code. It uses few of them.
- Next: compile an evaluation that passes the first limit with the JIT, where the optimizer already runs. The
  code must keep what the interpreter guarantees: a budget charged by each loop and each call, and accesses
  that stay in the memory of the evaluation. Both can be instructions added to the IR. The interpreter
  stays for the short evaluations, and for the targets without a JIT.
- Done when: an endless `#run` and an access out of the program are still reported at their place, and the
  semantic pass of `core` spends less than 20 ms in its evaluations.
- Related: std.compiler.012

### std.compiler.029 — Bring the analysis of the views under a tenth of the semantic pass

- Tags: #optim #safety #compiler
- Evidence: the analysis adds 14 % to the instructions of the semantic pass on `core` and `pixel`, and 18 % on
  `gui`. Without the summaries of the calls, it adds 8 to 9 %, but finds 81 of the errors that
  `tests/sanity` expects in place of 243. It took 57 % on `gui` before the first corrections.
- Evidence: no function is slow by itself on `gui`. The 100 slowest of 20000 take a third of the time, and the
  time goes to the blocks that are visited again, five times in the large functions with loops.
- Evidence: in safe, the analysis takes 14 % of the time of the semantic pass of `swagcapture` with one thread and
  16 % of the one of `swagscope`, then 10 % of both with four. The functions that call each other stay on one thread.
- Next: skip a function that neither stores nor returns an address. Then visit again only the instructions that
  depend on a fact that changed, in place of the whole block. Generic instances with the same code can share
  one summary.
- Done when: the analysis adds less than 10 % on `core`, `pixel` and `gui`, with the same reports.

### std.compiler.030 — Shorten the first run of a script

- Tags: #optim #startup #compiler
- Evidence: on four threads, the first run of a script that imports `core` and prints one line takes 32 ms once
  the syntax of the modules is in the cache. A script that opens a window starts with the functions that others
  used, while the rest is compiled. After a change, `examples/scripts/chess.swgs` runs after 0.45 s and draws
  its window after 0.8 s; 0.25 s of this are its own work. The lowering of the first part takes 0.33 s on one
  thread. The very first script of a set of modules still waits for all of them: 2 s for `chess.swgs`.
- Next: make the lowering of the first part cheaper.
- Done when: the window of `chess.swgs` is drawn less than 500 ms after a change.
- Related: std.compiler.024

### std.compiler.034 — Decide the tolerance of the second lossy pass of JPEG 2000

- Tags: #design #test #conformance #image #compiler
- Evidence: the test of `std/modules/pixel/tests` in `image.exr.j2k.swg:29` accepts a relative distance of
  1e-3 after a second lossy pass. In a release executable, one sample of 1360 is at 1.27e-3. In safe, where no
  multiplication is fused, the largest distance is 0.954e-3, which nearly reaches the tolerance already.
- Next: compute the distance that the quantization of this pass allows, then set the tolerance from it, or find the
  product whose fusion moves the sample.
- Done when: the native tests of `pixel` pass in release, with a tolerance that has a stated reason.

### std.compiler.035 — Record the last golden images with `swc`

- Tags: #test #validate #rendering #tooling
- Evidence: decision of the owner: `release` fuses the multiplications, and every golden reference comes from `swc`.
  210 references were recorded again on Linux: `pixel` 1, `gui` 42, `swagvault` 9,
  `swagcapture` 55, `swagscope` 95 and `prism` 8, one of them a text. Windows passes the first 202. Without the fusion, every image compared with the references of before was
  the same, 5 of `prism` among them. The light image
  `spot` and the text `graph/lod.clusters` of `prism` were not compared without it.
- Evidence: three of the references of `prism` have a second version for Windows (`upscale-30`, `sky-noon` and
  `graph/lod.clusters`), and `swc` on Linux now gives exactly that version.
- Evidence: a chart axis of `swagscope` showed "-0%" with the fusion. The application now computes its ticks with
  `chartTickValue`, and its images did not have to change.
- Evidence: the four video images `menus.video.frame.paper`, `menus.video.options`, `menus.video.subtitles.fr.paper`
  and `viewer.video.shortcuts.ink` do not depend on the fusion and are right: two independent builds without the fusion
  gave the same pixels, and the references are within one level of them.
- Next: pass the goldens of `prism` on Windows.
- Done when: every golden pass of the repository is green with `swc` on both systems.

### std.compiler.036 — Pass the language suites on Windows

- Tags: #test #validate #windows #compiler
- Evidence: `swc suite -d tests/<suite> -bc release` passes every source of `jit`, `sema`, `errors/sema`,
  `errors/native`, `sanity` and `native` on Linux, and those of `safety` with `--tag Swag.AllocatorSafety`, which the
  allocator needs in release. Windows has not run them since the last sources were corrected.
- Evidence: an executable for Windows whose constants replace more than the two low bytes of an address asks to stay at
  its base address, without `.reloc`. No such program has run on Windows: `union_constant_relocations` is one.
- Evidence: the JIT registers the unwind tables of its functions on Windows, for the test at `allocator.swg:672`.
  It was written and tested on Linux only: run the tests of `core` and of the compiler on Windows.
- Evidence: three more parts were checked for Windows by `swc sema --os windows` only: the line that a program writes
  before a wrong pointer or too much stack ends it, the reservation of 8 MiB for a thread, and the stack limit
  of the JIT for a function that is called on another stack.
- Next: run the suites on Windows with `-e native` too.
- Done when: the suites of `tests` pass on both systems, or each source left has its reason in the design document.
- Related: std.compiler.009

### std.compiler.037 — Store the large constants that are almost all zeros once, or not at all

- Tags: #optim #validate #memory #startup #windows #compiler
- Evidence: the constants of `swagscope.exe` had 54.7 MB in release, mostly zeros. They were the default values of large
  structs, written whole again for each struct that holds one. Nested copies are now left out, and long runs of zeros are
  not stored: `.const` has 12.3 MB, and the file 39.2 MB, when `swc` makes it on Linux.
- Next: compare the time that `swagscope` takes to start on Windows, before and after.
- Done when: the start of the program is not slower.
- Related: std.compiler.020

### std.compiler.040 — Follow an HTTP redirect on Windows

- Tags: #bug #investigate #windows #net
- Evidence: `std/modules/net/tests/cases/functional/http.swg:167` ends with `uncaught runtime error
  [[Net.NetworkError]]` at line 176 with `swc`, on Windows 11 in release.
- Next: print the code of the error, then compare the call of WinHTTP that fails.
- Done when: `python tools/tool.py std test net -bc release` passes.

### std.compiler.044 — State what a foreign function without a borrow summary does

- Tags: #design #safety #api #language #compiler
- Evidence: a call follows the `returns`, `stores`, `into`, `frees` masks and their indirect forms that
  `Swag.BorrowSummary` gives to a function of the C convention. A structure that is passed or returned by value, the
  lists of fields and globals, and the functions that a module exports with the Swag convention are not followed.
- Evidence: a foreign function without a summary is taken as one that keeps nothing. No diagnostic tells that the
  borrow rules stop there.
- Evidence: a written summary that leaves out `observesExternal: false` states that the function can copy an address that
  its caller clears afterwards.
- Evidence: `win32` declares 483 foreign functions and `linux` 152. An address is among the parameters of 321 and 113 of
  them. Only 4 and 13 have a summary, and each one says `observesExternal: false`.
- Next: choose what a foreign function without a summary does: either it may keep all that it receives, or its call
  needs the marker of std.compiler.046. Both change nearly all the declarations that receive an address.
- Done when: the choice is in the language reference and in the compiler.
- Related: std.compiler.046

### std.compiler.046 — Give the unchecked memory operations one visible marker

- Tags: #design #safety #language #compiler
- Evidence: a cast to a pointer, an index on `[*] T`, a pointer arithmetic, a read of the other member of a union, a
  raw copy and a foreign call can all break memory, and nothing common marks them. The `GAP` comments of
  `tests/safety/corpus` show programs of this kind that are accepted.
- Next: list these operations in `std`. Sort them in three groups: proven, checked by the code around, or trusted.
  Then choose the marker, and the condition that each operation asks for. [Rust separates the two
  roles](https://doc.rust-lang.org/reference/unsafe-keyword.html): stating a condition, and stating that it holds.
- Done when: an operation that nothing proves needs the marker, and its diagnostic names the missing condition.
- Related: std.compiler.044, std.compiler.047, language.design.055, language.design.067

### std.compiler.047 — State what a program without unchecked operations cannot do

- Tags: #test #doc #safety #language #compiler
- Evidence: the pages `013_002_safety.swg`, `013_003_sanity.swg` and `013_004_borrowing.swg` of the reference each
  describe a mechanism. None says whether a use after free, a read out of bounds or a race is possible in a program
  that uses no unchecked operation, nor in which configuration.
- Evidence: the [Strict Safety reference](../site/language.html#_013_006_strict_safety_swg) now lists
  a set of verified opt-in checks, the runtime guard defaults and the boundaries that need review.
  The remaining classes in the corpus still need their guarantee and verification case.
- Next: list the classes of faults of `tests/safety/corpus/README.md`, with what excludes each one and where.
  Publish the page once std.compiler.046 has settled the marker.
- Done when: one page of the reference states it for each class, and a test of `tests` backs each statement.
- Related: std.compiler.046, std.compiler.050

### std.compiler.048 — Let a module declare the unchecked operations that it uses

- Tags: #feature #design #security #safety #language #compiler
- Evidence: a program that imports a module does not learn whether it makes addresses, calls foreign code or touches
  the disk. A `#run` that calls `File.writeAllText` writes its file during `swc run`, before the program starts.
- Next: after the list of std.compiler.046, count which modules of `std` need each kind of operation. If most need
  none, choose the field of `module.swg` and the diagnostic.
- Done when: a module that uses an undeclared operation does not compile, an importer can refuse one, and the code that
  runs at compile time follows the same rule.
- Related: std.compiler.044, std.compiler.046, std.compiler.058

### std.compiler.049 — Give the largest stack that a program can use

- Tags: #feature #safety #compiler
- Evidence: a stack that is exhausted is only seen while the program runs. The compiler knows the frame of each function
  and the direct calls. Only a recursion, an indirect call and a function that foreign code calls have no bound.
- Next: add the frames along the direct calls of each entry point, and list the functions that remove the bound.
- Done when: a program without them gets a size in bytes, and the others get the list of what prevents it.
- Related: language.design.071

### std.compiler.050 — Prove a guard once in place of at each turn

- Tags: #optim #safety #compiler
- Evidence: read in the code of `safe`. The four loops have no guard in the form that normally runs: `for i in n` that
  reads `a[i]`, the loop on an `Array`, the one over `a.count`, and the one that reads `a[i]` and `b[i]` after
  `if a.count != b.count { return 0 }`. The first two are copied without their guards by `loopguardmover.swg`, and the loop that
  was written runs, with its guards, when one of them would fail.
- Evidence: `swc build --module std/modules/core -bc safe --show-checks --export-api-dir <dir>` counts what stays in
  `core`: 12771 tests, 5954 of them in loops, for 17787 and 9270 before. 6980 look for an overflow (10275 before), 1191 for an
  index (2681). The loops that were copied still count.
- Evidence: an overflow is told by the flags of the operation (`overflowflags.swg`), and a product of 64 bits looks at its high
  half in place of a division. In the code of `swc` in `safe`, 29 of the 265 tests of signs stay as written.
- Evidence: time added to `release` by the guards of indices and integers only, on a shared machine where two runs differ by 10%.
  On the video, without and with the flags: `h264` 37 and 14%, `h265` 10 and 12%, `mpeg2` 25 and 24%, `mpeg4` 22 and 4%,
  `vp8` 13 and -4%, `vp9` 21 and 6%. `mpeg2` runs 55 then 20% more instructions than `release`. The median of the codecs is near
  10%. This is still over the limit of 3%.
- Evidence: the kernels `matmul`, `saxpy`, `cmul`, `nbody`, `spectral`, `trialdiv` and `mandel` are within the noise of
  `release`; `spectral` took three times its time and `trialdiv` twice before the flags. `collatz` and `fib` take twice their
  time: the choice of a turn becomes a jump, and the sum of two calls no longer becomes a loop. `imix` takes seven to ten times
  its time, because a loop whose sums can overflow is not written with vectors.
- Evidence: `indexsimplifier.swg` alone, which folds the tests that the bounds of a counter decide, leaves 17169 tests in `core`.
  With `guardprover.swg` the total is the same as before it, so the prover already removed these. It finds them with the ranges
  that its other proofs need, so nothing was taken out of it. The other pass also folds tests that lead to no trap, and both stay.
- Evidence: 12 of the 13 kernels that end in `safe` take 2 to 74 times their time. Without the guard of borrowed values
  (`Swag.SafetyWhat.ValueBorrow`) alone, they take about the times above, so most of the rest is this guard.
- Evidence: what stays compares mostly values read from memory, or sums without a known bound. For complete groups,
  `i < n / width` now proves `i * width + offset < n` for constant unsigned widths and offsets below the width.
  On Linux this removes 38 index checks from `core` in `safe`, 36 in loops (5434 to 5396, 3469 to 3433 in loops).
- Evidence: the `raster` pixel loop retains one index check shared by both image arrays. Asserting the clipped coordinate bounds
  outside the loop makes that check and three integer overflow checks redundant, but does not make the benchmark faster. Color
  conversions and the conditional pixel counter still have checks.
- Evidence: the machine code of `raster` shows where that time goes. In `release` the pixel loop works on eight lanes with
  masked loads and stores. In `safe` it stays scalar, with the tests of the index, of the two conversions, of the sum
  of the color and of the counter. `safe` takes 1.72 times the time of `release` (193 and 112 ms, best of 15
  alternated runs, one core, `0adaf96f5f`). Removing a few tests gains nothing while one is left: `vectorizer.swg` has to
  leave for the scalar loop when a lane fails a test, before the first store of the step.
- Evidence: read in the code, a vector step is one pseudo instruction without a successor, so a failing lane has nowhere
  to go before the stores. It takes a step split in a part that tests and one that stores, or a second exit that register
  allocation knows. `isCandidate` and `LoopFlattener.findLatch` also refuse the jumps to the traps.
- Next: measure first the other way, which leaves the vectorizer alone: a loop that only reads and gathers the failures
  of the tests, then the loop without tests when none fails, or else the loop as written.
- Evidence: in `wrap`, the inner search keeps checks on differences of prefix lengths, the square of the remaining width, and
  the sum with a saved cost. Moving the last-line test outside the search and combining the sign and square tests did not make
  the search faster. The bounds depend on earlier writes to the prefix and cost arrays.
- Next: trace the bounds through the floating-point selection and the checked conversion, including NaNs and out-of-range values.
  Measure the pixel loop after each proof and keep the checks where an input can fail. Check which bounds on the prefix and cost
  arrays in `wrap` can follow from their initialization and updates. Read which guards stay in `mpeg2`, `h265` and `zstd`.
  For arrays whose sums can overflow, look at computing a group with vectors and using the original loop to report any failure.
- Evidence: in `swc` itself, nearly all the cost is the guard of borrowed values. `sema` of `core`, user time, one thread, best and
  median of 9 alternated runs: `release` 0.78 and 0.81 s, `safe` 1.65 and 1.70 s, and 0.80 s for `safe` without this
  guard. With cheaper records, the proof on the variables of the stack and `dropRelays`, `safe` takes 1.26 and 1.31 s.
  `sema` of `truetype` opens 0.97 million borrows in place of 3.16. Half of those left are the allocator that `Array` gives to `Memory`.
- Evidence: the writes near one address share the answer of `__guardWrite` (`guardsharer.swg`). In `swc`, 1079 guards go and 2899
  depend on another one, in 1187 functions. The machine code in `safe` is 4.3% smaller for `swc`, 5.5% for the
  applications and 5.9% for the examples. `sema` of `truetype` runs 7% fewer instructions, but its time and the one of `core`
  stay within the noise (1.20 s before and after, best of 28). The 12 kernels where safety costs the most do not change: what they pay is
  the overflow and index checks, and the loops that these keep from vectors. A program that writes in the fields of its
  accounts while a call holds one of them goes from 2.3 to 1.5 times its time in `release`.
- Evidence: most loops of real programs that have vectors in `release` lost them in `safe`: 527 of 565 in `swc`, 1084 of
  1401 in the modules of `std`, 1516 of 1954 in the applications (`53dd18ae36`). About 65% of them have a guard of borrowed values.
  `loopguardmover.swg` now asks about all the writes of a loop before it, and tests the ends of `4 * i + 3`. The loops with vectors in
  `safe` go from 52 to 106, from 352 to 627 and from 475 to 1010. A GIF is decoded in 2.5 ms in place of 3.8 (1.8 in
  `release`); the other formats that take over 1 ms stay within 4%, which is the noise. A program that
  mixes voices while a call holds one goes from 1.94 to 0.12 s (0.04 in `release`).
- Evidence: this changes what runs and not what `--show-checks` counts, as the loop that was written stays: 90851 then 90915 tests in
  `swc`, 763527 then 762959 in the applications. `sema` of `core` stays within the noise (1.23 s, median of 12). The code in
  `safe` is 0.4% larger for `swc`.
- Evidence: the loops of `imix`, `knapsack`, `floyd`, `dct`, `edit` and `wrap` do not change. They test whether a sum or a product
  of numbers that they just read from memory overflows, which nothing known before the loop can tell. In the small loops with such a
  test, the first one that stays most often in `swc`, `std` and the applications is an index read from memory, then a count that a write
  of the loop could change.
- Evidence: without the test of the writes, `sema` of `core` would gain about 0.15 s of 1.26, and without the work of
  `__valueBorrowEnter` and `__valueBorrowLeave` about 0.18. Each of these two takes a lock. Block counters of 32 bits, and
  consecutive ones for a page, change nothing.
- Evidence: the allocator that `Array` gives to `Memory` keeps its borrow. It is given to an indirect call, which could write the field.
- Next: look for a way to publish a borrow without a lock, or for proofs that remove more of them. For the kernels, start
  with the overflow checks of `imix`, `knapsack` and `floyd`.
- Done when: these four loops have no guard inside, the errors keep their place, a report counts what stays in
  `core` for each kind of guard, and the last measures are here.
- Related: std.compiler.074, language.design.067

### std.compiler.053 — Offer an edit for a mistyped name

- Tags: #feature #build #compiler #tooling
- Evidence: `unknown name 'compte'` and `struct 'Item' has no member 'valeu'` come with `help: use 'compute' instead`,
  but without an `edit` record, so `swc fix` cannot apply them. Only corrections of the parser write one, such as
  `and` for `&&`.
- Next: write the edit when only one name is near enough, in a source that the user wrote. Then look at the missing
  closing token, when its place is certain.
- Done when: `swc fix` repairs both programs, and two names at the same distance give no edit.
- Related: std.compiler.057

### std.compiler.054 — Answer a question about the meaning of a source

- Tags: #feature #api #build #compiler #tooling
- Evidence: no command gives the type of an expression, the overload that a call selects, the declaration behind a name
  or the uses of a symbol. `sema` computes them and prints none. No command shows the text of an expanded macro and
  where each part comes from. The semantic pass of a script that imports `core` takes about 0.1 s, so a command that
  answers one question can start from nothing.
- Next: add `swc query`, with a place in a source. Start with the type and the declaration, then the overload with
  its conversions and defaults, then the uses in a workspace, then the expansion of a macro.
- Done when: one command each gives them, with places in the sources that the user wrote, and says when a place has no
  answer or several.
- Related: std.compiler.055, std.compiler.056, std.compiler.059, std.compiler.069

### std.compiler.055 — Check a change before it is written

- Tags: #feature #build #compiler #tooling
- Evidence: the module accepts sources from memory, but the commands only read files. A tool has to write a change
  in the checkout to know whether it compiles.
- Next: accept a list of files to add, replace or remove, with the digest of what each one replaces, for `sema` and for
  the queries of std.compiler.054.
- Done when: a change is checked with the real module and its imports without a write, with the messages that the same
  files on disk give, and a digest that does not match is refused.
- Related: std.compiler.054, std.compiler.056

### std.compiler.056 — Report the calls whose meaning changed

- Tags: #feature #build #compiler #tooling
- Evidence: a new import, a new overload or another default value can change what a call does in a source that still
  compiles. A difference of texts does not show these calls.
- Next: compare two states of a module: the function that each call selects, its conversions and its defaults. Find
  the same call again when only its line changed.
- Done when: tests with a new import, another parameter type and another default list exactly the calls concerned, and
  a new layout lists none.
- Related: std.compiler.054, std.compiler.055, language.design.050

### std.compiler.057 — Propose cleanups that keep the meaning of a program

- Tags: #feature #refactor #build #compiler #tooling
- Evidence: a search on the text finds functions that only return an expression, variables used once and long
  qualifiers. It cannot tell which ones hold an owner, choose an overload or set the order of the effects.
- Next: start with a missing import that only one module can satisfy, the qualifier of a name, and the names of
  arguments. Check each proposal by compiling the result, and show it as `edit` records.
- Done when: each proposal keeps the overloads, the order of evaluation and the end of the owners, a second run proposes
  nothing, and tests refuse the changes that would alter them.
- Related: std.compiler.053, std.compiler.054, std.compiler.055, language.design.058

### std.compiler.058 — Say what a command runs and what it changes

- Tags: #feature #doc #security #build #tooling
- Evidence: `--dry-run` shows the inputs and the stages, but not which `#run` would start, which directories would be
  written, or that a cache would be. The help of a command does not say that it executes code of the project.
- Next: list for each command what it reads, writes and starts. Put it in `swc help <command>`, and let `--dry-run`
  name the setups and the directories. State which commands never run code of the project.
- Done when: a caller learns all of this without running code of the project.
- Related: std.compiler.048, std.compiler.059, platform.portability.009, platform.portability.080

### std.compiler.059 — Separate what a program prints from the records of the compiler

- Tags: #bug #feature #test #build #compiler #tooling
- Evidence: a test that prints `hello` without an end of line before it fails gives
  `hellot002.swg:3:53-59: error[sema_err_assert_failed]`. The text of the program and the records share the same output, so
  a program can also print a line that reads as a record.
- Next: give the text of the program its own channel, in the JIT and as a file, and at least start each record on a new
  line. Show the text of a failed test with its test, and the version of the format in `swc info`.
- Done when: a tool reads the records alone, whatever the program prints, also when it stops early.
- Related: std.compiler.054, std.compiler.058, std.compiler.061

### std.compiler.060 — Explain why a module is in a program

- Tags: #feature #build #tooling
- Evidence: `info` lists directories, and `--dry-run` lists the modules of a workspace without their
  imports. Nothing says which import brings a module in, nor from where it is taken.
- Evidence: two modules that import each other give `workspace dependency cycle detected involving module 'alpha'`. The
  message has no place in a source and does not name the other module.
- Next: print the imports of each module, with the directory that was chosen, and answer why one module is there. Use
  the same path for the message of a cycle.
- Done when: a workspace with a shared dependency shows both importers, and a cycle names each of its imports with its
  place.
- Related: std.compiler.058

### std.compiler.061 — List the tests, and run one of them again

- Tags: #feature #test #build #tooling
- Evidence: a test has no name but its place, such as `t002.swg:2`, which another line changes. `--test-file` and
  `--test-tag` choose groups. No option lists the tests that they choose, nor runs a single one.
- Evidence: in an executable, a test that stops ends the run. The report says `2 did not pass`, and not that a third
  test never started.
- Next: choose an identity that stays when lines move. Add an option that lists the selected tests, with their file and
  tags, and one that runs one of them. Print the command that repeats a failure.
- Done when: this command repeats the failure after a line was added above, the list and the run agree in the JIT and as
  a file, and the report counts the tests that did not start.
- Related: std.compiler.059, std.compiler.062, std.compiler.063

### std.compiler.062 — Show the values of a comparison that fails

- Tags: #feature #test #tooling
- Evidence: `Swag.check(f(10) == 10)` reports `check does not hold: f(10) == 10`, and not that `f(10)` was 11.
- Next: keep both operands of a comparison in a check, each evaluated once, and print them within a limit. Start with
  numbers and strings, then the first element that differs in a sequence.
- Done when: the message has both values in the JIT and as a file, and a test counts the evaluations of the operands.
- Related: std.compiler.061

### std.compiler.063 — Run the tests in another order, and several times

- Tags: #feature #test #flaky #tooling
- Evidence: the tests run in the order of the sources. Nothing changes this order or repeats them, so a test that only
  passes after another one is not seen.
- Next: add an option for a random order with its seed, and one for a number of runs. Print the seed.
- Done when: a failure that depends on the order comes back with its seed, in the JIT and as a file.
- Related: std.compiler.061

### std.compiler.064 — Check the format without writing

- Tags: #feature #build #tooling
- Evidence: `swc format --dry-run` counts the files that it would rewrite, exits with 0 and names none.
- Next: add a mode that names each file that differs, also when only its line endings do, and exits with an error.
- Done when: the check changes no byte, fails when a file differs, and can show the difference.
- Related: std.compiler.065, std.compiler.066

### std.compiler.065 — Format what an editor holds

- Tags: #feature #build #tooling
- Evidence: `swc format` reads paths and writes the files back. An editor cannot format a text that is not saved, nor
  a selection, and a source that does not parse is left as it is.
- Next: read a text from the standard input and write the result, with a file name that finds its `.swc-format`. Then
  accept a range of lines, and state how far it extends. Then format the parts of an incomplete source that parse.
- Done when: an unsaved text, a selection and an incomplete source are formatted without a file, and the rest of the
  text keeps its bytes.
- Related: std.compiler.064

### std.compiler.066 — Leave directories out of a format run

- Tags: #feature #build #tooling
- Evidence: a run on a directory or a module skips only the hidden directories. A generated or foreign source that is
  visible is formatted with the others.
- Next: choose where the excluded paths are written, `.swc-format` or a file of their own, and how nested rules combine.
- Done when: the check and the rewrite leave out the same files, and a file named with `--file` is still formatted.
- Related: std.compiler.064

### std.compiler.067 — Write the public API of a module as data

- Tags: #feature #doc #api #tooling
- Evidence: `makeModel` gives the public API of a module to a program that uses the library. The `doc` command only
  writes pages, so another tool has to read HTML. Nothing lists the public declarations without documentation, and
  nothing compares the API of two versions.
- Next: write the model beside the pages, with an identity for each declaration that does not depend on its place. Then
  use it for two reports: what has no documentation, and what was added, removed or changed since another model.
- Done when: a test reads the file back, the identities are the same after an unrelated edit, and both reports have a
  test for each case.
- Related: std.compiler.069, std.compiler.071

### std.compiler.068 — Search all the modules from any page

- Tags: #feature #design #doc #ui #html #tooling
- Evidence: a page holds the index of its own declarations, so a search in `std.core.html` never finds `Gui.Wnd`.
  [design-swag-identity](../.agents/skills/design-swag-identity/SKILL.md) wants each page to be one file that needs no
  other.
- Next: choose between a page `search.html` with the index of the whole workspace, and links to the other modules when
  a search finds nothing.
- Done when: a search typed on any page leads to a declaration of another module, and the other pages stay single files.

### std.compiler.069 — Give the documentation and the examples without a network

- Tags: #feature #doc #build #tooling
- Evidence: `swc help <command>` lists options, without an example or a default. `swc new` makes a script or a module
  and nothing else. The reference, the pages and `examples` are only found in a checkout or on the site, whose
  version can differ from the compiler.
- Next: use the data of std.compiler.067 for `swc docs show` and `swc docs search`. Describe each example: what it
  teaches, what it needs, what it writes or opens, and how to check it. Then list, show, copy and run them.
- Done when: without a network, a newcomer finds a language rule, a function of `core` and an example of the same
  version as the compiler, and gets from an empty directory to a program with a test.
- Related: std.compiler.054, std.compiler.067, std.compiler.070

### std.compiler.070 — Compile the examples of the documentation comments

- Tags: #feature #test #doc #tooling
- Evidence: `swc doc` colors a block of Swag code and compiles none. A comment with `let a = zork(1)` gives a page and no
  message.
- Next: make a test of each block, with a mark for the ones that are not complete and one for an expected error. [Rust
  does so](https://doc.rust-lang.org/rustdoc/write-documentation/documentation-tests.html).
- Done when: every block of `std` without a mark compiles, and a broken one is reported at its place in the comment.
- Related: std.compiler.069

### std.compiler.071 — Report a documentation reference that leads nowhere

- Tags: #bug #feature #doc #tooling
- Evidence: a comment with `[[nowhere]]` and `[text](#zork)` gives a page that shows the first one as plain text and
  links to an anchor that does not exist. `swc doc` says `doc ok`.
- Next: report a reference that has no target, several, or one that is not public, at its place in the comment or the
  page. Leave links to other sites alone.
- Done when: `swc doc --no-output-doc` fails on both, and accepts a reference to another module.
- Related: std.compiler.067, std.compiler.068

### std.compiler.072 — Reuse the work of what did not change between two builds

- Tags: #optim #build #compiler
- Evidence: `swc build` keeps the files of a module when none of its inputs changed. It also keeps what it knows of
  the imports of one module, see `HeldImports`. Before that, with four threads, on 2026-12-24, in seconds:

  | | `swagcapture` release | safe | `swagscope` release | safe |
  | --- | --- | --- | --- | --- |
  | Whole build | 7.5 | 8.3 | 16.8 | 19.5 |
  | Semantic pass and analyses | 4.7 | 6.1 | 11.0 | 15.4 |
  | Optimizer, machine code and file | 2.6 | 2.0 | 5.5 | 3.8 |

- Evidence: reading and parsing the sources takes about 0.15 s of these, so the syntax cache alone gives nothing here.
- Evidence: the bodies of the imported modules take 2.6 of the 2.8 s of the bodies of `swagcapture`, and 4.8 of 5.8 s for
  `swagscope`. The analysis of the views takes 1.0 and 2.4 s, evaluations at compile time 1.2 and 3.2 s. One of them,
  in `sky.builtin.swg` of `swagscope`, takes 1.6 s.
- Evidence: an edit in one body of `swagscope`, `gui` or `core` changes the IR of 1 function of 63 838, and the optimized
  code of the same one. In `Array.realloc`, which is generic and copied in its callers, it changes 450 functions before the
  optimizer and 1 076 after it, 3.4% of the code. A key made of all that a function reaches would drop 29 445 of them:
  it must name the functions that the optimizer read.
- Evidence: two builds of the same sources give the same file, but for the date that `actionabout.swg` asks at compile time.
- Evidence: keeping the results of the long evaluations was tried and removed on 2026-12-24, as it only saved 0.13 s in
  `swagscope` and nothing in `swagcapture`: optimizing only what an evaluation calls had made them much cheaper.
- Evidence: 800 MB written in a file are mapped again at a fixed address in 0.1 ms, and a change in 2% of the pages takes
  10 ms. Writing them takes 0.3 s. The semantic pass uses 0.8 GB at its peak for `swagcapture`, 1.5 GB for `swagscope`.
- Evidence: the sources of the imports come before those of the module, so an edit of the module moves no position of theirs.
- Evidence: with the kept imports, on a loaded machine, an edit takes 5.2 s in place of 7.2 for `swagcapture` and 13.0 in
  place of 19.0 for `swagscope`. The semantic pass of `swagcapture` takes 2.0 s in place of 4.1: 0.3 for the bodies, 0.7 for
  evaluations and 0.9 for the views, which `reportViews` judges again for every function of the imports.
- Evidence: under Wine 9, a compiler for Windows built on Linux keeps the imports too. An edit in `swagvault` takes 3.0 s in
  place of 5.2 in release, 2.8 in place of 4.9 in safe, with the same file, and its tests pass.
- Evidence: on Windows, on 2026-12-24, the compiler stays at one address between two builds, and the file of a program built
  after an edit is the one of a build from nothing, but for the date. The builds of `swagscope` in release take 7.2 s from
  nothing, 7.7 to make the memory and 5.3 with it; an edit of one file then takes 5.9 s. Giving the free pages back to
  the system made the second one take 47 s.
- Evidence: since the analyses of the views and of the releases run together on every thread, and the passes on a module read
  it once, `swagscope` in release takes 12.4 s from nothing in place of 13.8 with four threads, and an edit takes 7.3 to
  8.1 s. An edit of `swagcapture` takes 2.9 to 3.4 s. The views and the releases take 0.72 to 0.84 s of this edit in
  `swagscope`, where the imports have 80% of the instructions, and 0.31 to 0.34 s in `swagcapture`, where they have 95%:
  step 3 can save about 0.6 and 0.3 s at most.
- Evidence: `KeptCode` keeps the optimized code of a release program since 2026-12-24. With four threads and both compilers
  measured in turn, an edit of `swagscope` takes 5.1 to 5.8 s in place of 7.1 to 8.1, and one of `swagcapture` 1.7 to 2.2 s
  in place of 2.9 to 3.4. The optimizer takes 0.2 s in place of 2.4 in `swagscope`, and the machine code 0.8 s. A build
  from nothing takes the same time but for the noise, which is about 1 s.
- Evidence: changes made at random in the sources of the program, `core`, `gui`, `pixel` and the runtime, 1 to 12 at once,
  were built with what is kept and from nothing. The 35 pairs of files are the same but for the date.
- Evidence: `KeptPieces` keeps the machine code since 2026-12-26. On Linux with four threads, an edit of `swagscope` in
  release takes 4.3 to 4.6 s in place of 5.5 to 5.7, with a third less of processor time. A build from nothing takes the
  same time and memory. 48 random edits of `swagvault`, `gui`, `pixel` and `core`, release and safe, gave the file of
  a build from nothing but for the date. Not measured on Windows.
- Evidence: the functions of a module reach 70 to 88% of the instructions of its imports, so analyzing only the views of what
  the module reaches would save little.
- Evidence: `KeptJudgments` keeps the summaries of the views and of the releases with the imports since 2026-12-26. All the
  functions of the imports are taken but for one or two, and the summaries are those of a whole analysis for the 160 000
  functions of the three applications. On Linux with four threads, an edit takes 0.41 s in place of 0.51 for `swagvault`,
  0.98 in place of 1.21 for `swagcapture` and 3.65 in place of 4.35 for `swagscope`. The file of the imports takes 1% more.
- Evidence: the first call of a program to a function that the compiler evaluates only needs what this function calls since
  2026-12-26: the sky of `swagscope` takes 131 ms in place of 455.
- Not verified: that the kept imports are found again after a restart of Windows. When they are not, each build only
  starts from nothing.
- Next, in this order, each step being useful alone:
  5. Keep the module itself in the memory of `HeldImports`. When only bodies changed, check these again, with what ran
     them, copied them or inferred a type from them. Any other change goes back to the imports alone. Each source then needs
     room of its own for its positions.
- Decision to take: whether step 5 can give a file with the same code in other places than a build from nothing.
- Done when: an edit in one body writes again only the functions that depend on it, the result is identical to a build
  from nothing, and a new option, compiler or target reuses nothing wrong. A test makes edits at random, and compares each
  build with one from nothing.
- Related: std.compiler.013, std.compiler.030, std.compiler.096

### std.compiler.073 — Set a memory budget for the compiler

- Tags: #optim #memory #build #compiler
- Evidence: on Linux with four threads, the peak of a build of `swagscope` is 890 MB in release and 957 MB in safe.
  It is at the analysis of the views, a little above the evaluations that end the bodies. The instructions then take
  200 MB, the trees 100, the tokens 59, the symbols 57, the texts 47 and the marks 35. The writer of the file stays
  under 810 MB, now that the allocator gives back what it keeps before the optimizer and before that writer.
- Evidence: on 2026-12-26 the program is larger, and the peak in release was 1193 MB, then 1128 once the marks and the
  instances asked again took less. The instructions take 166 MB, the trees and their lists 125, the tokens 72, the symbols
  45, the texts 57 and the functions 79. The build that keeps the imports had a peak of 2023 MB, and has 1827 of which
  half are pages of its file. An edit then takes 0.9 GB, and 0.7 GB of pages of this file.
- Evidence: each thread of the analysis of the views adds about 15 MB: 60 MB with one thread and 100 with four.
- Evidence: about forty places read the trees by their source, and some of them resolve a symbol of the runtime after the
  bodies. A task can still write the trees of a module for the next command.
- Next: list what reads the trees once the bodies are written, with a compiler in safe that finds them empty, then
  free those of the imported modules there. Let a command compare a build with its limit.
- Done when: the builds of `core`, `gui` and `swagscope` have a limit that a command checks, and stay under it.
- Related: std.compiler.072

### std.compiler.074 — Read the buffer of a collection once before a loop

- Tags: #optim #safety #simd #compiler
- Evidence: a product of matrices in three local `Array!{f64}` loads the buffers of two of them again for each element,
  and stays scalar. A sieve on a local `Array!{bool}` also loads its buffer again at each turn. The address of the
  variable was given to `resize`, so any store could change it. A loop that sums a `*const Array` that is a parameter is vectorized.
- Next: tell for each function which parameters it neither keeps nor gives to someone who does. A local variable whose
  address no call kept cannot be changed by a store through another address. `CallSummary` already follows addresses for the
  borrow rules, but a lifetime is not a proof that two addresses differ.
- Done when: the inner loop of the product loads no buffer and is vectorized, and tests keep the loads when a call keeps
  the address.
- Related: std.compiler.012, std.compiler.050

### std.compiler.075 — Call the method of a known interface directly

- Tags: #optim #compiler
- Evidence: `var w: W1`, then `drive(w, n)` with `func drive(w: IW, n: u64)`. Once `drive` is copied in its caller, the loop
  still loads the address of the method from a constant table at each turn, and calls it there.
- Next: read a function address in the constants of the module as the direct function, so that it can be copied too.
  `IndirectResolver` does it for the closures. Then look at the allocator and the writer of a context that nothing
  changes in a region.
- Done when: this loop has no call, and an interface that the program can replace still calls its method.
- Related: std.compiler.074, std.compiler.076

### std.compiler.076 — Make a copy of a function for the constants of a call

- Tags: #optim #compiler
- Evidence: a hash called as `mur(p + i, 13)` runs its general code, with both loops, when it is not copied in the caller.
  Only two cases are handled: a parameter that is the same constant in every call, and a call with constants only.
- Next: when a constant decides a test, a number of turns or a table in the called function, optimize a private copy
  for it, and keep the copy only when it is clearly shorter. Share the limit on the size with the inliner.
- Done when: the call above runs a copy that never tests the length, the code of `core` grows by less than 1 %, and
  a constant that is only data makes no copy.
- Related: std.compiler.012, std.compiler.075

### std.compiler.077 — Write once the cleanup that the failures of a function share

- Tags: #optim #memory #compiler
- Evidence: a function with six `let x = try make()` of a `String` holds 21 drops: each failure writes the ones of all
  the variables before it. The number grows as the square of the calls.
- Next: let a failure drop its last variable, then go on with the code of the failure before it. A stop inside a drop must
  still show the right place, and the variables keep their order.
- Done when: the number of drops written in this function grows as the number of calls, with the counts and the order of
  `tests/native` unchanged. Give the size of the applications before and after.
- Related: std.compiler.078

### std.compiler.078 — Share the rare path of a function that is copied

- Tags: #optim #memory #compiler
- Evidence: a loop of `a.add(x)` on an `Array!{s32}` takes 186 instructions, as the whole path that allocates and moves the
  elements is copied with the short one, and it reads the fields of the array in memory. A larger function, such as
  `ConcatBuffer.addBytes`, is not copied at all, so its short path always costs a call.
- Next: copy only the short path of a function, and call the rest, chosen by what leads to a trap, a failure or an
  allocation. The source can also state it.
- Done when: the loop above calls one shared function to grow, `core` and the applications are smaller, and the
  programs of `bench/codegen-benchmark` are not slower.
- Related: std.compiler.077, std.compiler.084

### std.compiler.079 — Keep small structures out of memory

- Tags: #optim #compiler
- Evidence: `let p = up ? Pair{x, 1} : Pair{-x, 2}` builds each `Pair` on the stack, chooses between their addresses and
  reads the fields there. Two conditionals on the fields would stay in registers.
- Evidence: `acc = addv(acc, v)`, on a struct of three `f64` and a function that is not copied, writes the result in the
  frame, then copies it with two moves of 16 bytes that overlap.
- Evidence: a transposition that writes `r.r[j][i]` in four vectors of a local struct stores each lane alone, then reads
  whole vectors. The wide load waits for the narrow stores.
- Next: join the fields in place of the addresses for the conditional. Then let a lane of a slot be a part of its
  value when loops of known counts are written out. Then return a struct of two or three numbers in registers between
  functions of the program.
- Done when: the first and the third function use no stack, and `bench/codegen-benchmark` shows the gain of the second one.
- Related: std.compiler.012, std.compiler.074

### std.compiler.080 — Lower the entry cost of short dot products

- Tags: #optim #simd #compiler
- Evidence: a dot product of two slices of `u32` or `u16` into a `u64` tests the length twice, first
  for zero and then for 32, before entering the scalar loop on a short input. The scalar body is unchanged,
  but on lengths 6 to 13 the extra branch can cost about 4 percent. Starting the vector loop at 8 or 16
  costs much more: the horizontal sum then costs more than the multiplications saved.
- Next: use a known upper bound at an inlined call to omit the vector path when a full step cannot pay,
  and compare the entry layout of the two loops when the length is unknown.
- Done when: short lists cost no more than a scalar loop, with the same sums at every length in
  `tests/native/optimizer/widened_sums.swg` and no loss on long lists.
- Related: std.compiler.012

### std.compiler.081 — Divide the lanes of a vector together

- Tags: #optim #simd #compiler
- Evidence: `a / 7` on `#simd [4] u32` takes out each lane, multiplies it and puts it back. `a / d` makes four divisions
  and four tests of `d`. `a / 8` on `#simd [2] u64` shifts each lane alone. The vectorizer divides the lanes of a loop by a
  constant with vectors.
- Next: use the sequences of the vectorizer for a constant, for lanes of 16 and 32 bits, with and without sign. Then
  prepare the inverse of a scalar divisor once, and test it once. Keep the scalar code where vectors are slower, such as
  general 64-bit lanes.
- Done when: these operations have no scalar division, and tests cover zero, the least number divided by -1 and every
  width.
- Related: std.core.050, std.pixel.040, std.pixel.042

### std.compiler.082 — Use the optional instructions of the processor

- Tags: #feature #optim #simd #compiler
- Evidence: `Swag.vecDotAddPairs` always gives `vpmaddwd` and `vpaddd`, also where the processor has one instruction for
  both. A `#simd` value has 32 bytes at most. AVX-512 is only reached by the operations that a program asks for after it has
  tested the processor, and `--cpu` changes no generated code.
- Next: choose one kernel of `pixel` or `video` that gains from these instructions on a whole file. Compile it twice
  from one source, and test the processor once outside of its loops. Decide then whether values of 64 bytes are worth
  their cost in calls and in frames.
- Done when: one kernel is faster where the instructions exist, gives the same result elsewhere, and the size of the
  copies is known.
- Related: platform.portability.103, std.core.043, std.core.044

### std.compiler.083 — Tell the callers which registers a function leaves alone

- Tags: #optim #compiler
- Evidence: a loop that calls a small function without calls of its own still keeps its address, its counter and its
  total in the registers that every function must save, and saves four of them. The called function changes two.
- Next: record the registers that a function without calls destroys, once its code is written, and use it in the
  callers. The threads write the machine code in parts, so choose an order that does not depend on them. Leave out the
  functions whose address is taken.
- Done when: this loop saves no register, `bench/codegen-benchmark` is not slower, and the result does not depend on the
  number of threads.
- Related: std.compiler.012, std.compiler.013

### std.compiler.084 — Guide the optimizer with a run of the program

- Tags: #feature #optim #compiler
- Evidence: nothing records how often a call or a branch runs. The inliner, the choice between a branch and a selection,
  and the order of the functions in a file only use the shape of the code. A selection wins when a branch goes either way at
  random, and loses when it always goes the same way, which the code does not tell.
- Next: measure first what a profile could give: write by hand the frequencies of two programs of `bench/`. If the gain is
  worth it, count the calls and the branches in an option of `build`, and match them to the functions by their content.
- Done when: programs that were not used for the profile are faster too, an old profile is ignored without an error, and a
  build without one gives the same file as before.
- Related: std.compiler.078

### std.compiler.085 — Let a module keep its rounding of floats

- Tags: #design #conformance #language #compiler
- Evidence: `release` fuses a product and a sum, and the setup of the program that is built decides it for the code of all
  its modules. A library that needs exact results, such as `Prism.SoftGpu`, cannot ask for it in its own `module.swg`: it
  needs `Swag.StrictFloat` in each file, and only 8 of its files have it.
- Evidence: the preset of `release` also sets `noNaN`, `noInf` and `noSignedZero`, which nothing reads. `x != x` is
  tested as written.
- Next: choose whether the setting of a library wins for its
  own functions. Remove the three settings or give them a meaning, and state the rule in the reference.
- Done when: a module can keep its rounding in a program that fuses, or the reference says that `Swag.StrictFloat` is the
  way, and `Prism.SoftGpu` uses it.
- Related: std.compiler.034, std.softgpu.007

### std.compiler.086 — End a script with a window on SIGTERM

- Tags: #bug #crash #investigate #linux #compiler
- Evidence: on 2026-12-24, in WSL, `swc examples/scripts/flappy.swgs` stays open after SIGTERM, with `timeout 8`, and only
  SIGKILL ends it. `/proc/<pid>/status` shows that a handler catches the signal, although `backend/faults.linux.swg`
  installs none for it.
- Next: find which library installs the handler, with `strace -e rt_sigaction`, and whether the built program does the same.
- Done when: SIGTERM ends a script and a native program with a window.

### std.compiler.091 — Bring the checks of the CPU shaders to the speed they had

- Tags: #optim #safety #gpu #3d #compiler
- Evidence: `cpu.gi.emissive` and `cpu.gi.sky` of prism took 105 s and 117 s of processor time with `swc` in release on
  Linux, against 87 s and 90 s with the earlier code generator. Without the checks of the shaders
  (`PRISM_CPU_UNCHECKED=1`) they took 30 to 32 s and 32 s, against 29 to 30 s and 28 s. The machine was loaded, so a
  tenth means nothing.
- Evidence: in 60 samples of the first part of `cpu.gi.emissive`, `Machine.checkFlow` of
  `std/modules/prism/src/device/cpu/softgpu/spirv/checks.swg` held 43 of the 96 that did not wait. 27 of them were on
  its two lines that read the arrays of a lane, before the `switch` in the loop over the lanes. Its machine code was not read.
- Next: read the machine code of `checkFlow`: the reads of the two arrays, then the `switch` whose value does not
  change in the loop.
- Done when: the two tests take 87 s and 90 s of processor time or less, measured on a quiet machine.
- Related: std.softgpu.006

### std.compiler.096 — Build an application on the interfaces of the standard modules

- Tags: #feature #optim #design #build #compiler
- Put off by the owner: a program is compiled from the sources of its modules, and std.compiler.072 looks for the same
  speed. Do not start it before the owner asks for it.
- Evidence: with `--import-api-dir` for every module but `gui`, the semantic pass of `swagcapture` took 1.2 s instead of
  4.8, then stopped on the errors below.
- Evidence: every module of `std` exports its interface, for Linux and for Windows. Then `swc sema` of a program that
  imports one passes, except for `pixel`, `video`, `screen`, `gui` and `prism`: a `#run` cannot call a function whose
  code is only in a library. All of them stop on `Core.Latin1.compare` in `svg/parse.swg:1185` of `pixel`. Checked whole,
  their interfaces also stop in `image/decode/decode.swg:299` of `pixel`, `decode/reader.swg:26`, `encode/writer.swg:27`
  and `encode/heif/jpeg.swg:117` of `video`, `controls/pdf/encode.swg:253` of `gui`.
- Next: let a `#run` load the library of the host. First say what happens when the target is another system, whose
  library cannot be loaded, and what the variables, the context and the `#init` of a loaded library are. Then compile the
  three applications on the interfaces.
- Done when: the three applications compile on the interfaces of the standard modules and pass their smoke tests.
- Related: std.compiler.009, std.compiler.072

### std.compiler.098 — Run a checked compiler before each release

- Tags: #crash #test #investigate #build #compiler #tooling
- Evidence: a compiler built with `-bc safe` checks each index, and stops where the release one reads other memory.
  It found two faults of the compiler, in `leaveFailed` and `withoutModule`.
- Evidence: the crashes of 04:50 and 04:54 are unexplained: nothing shows that one of these two faults caused them.
- Evidence: on 2026-12-24 the checked compiler ran `sema` and `build` over std, apps and examples, for both systems and
  in both configurations, without a stop. With `-j 2`, `sema` took from 1 min 39 s to 4 min 39 s for one workspace and
  `build` from 2 min 43 s to 11 min 14 s, on a loaded machine. `tests/errors/lexer`, `parser` and `sema` passed in both
  configurations with their namespaces, as did `tests/errors/native`. The
  whole takes about two hours.
- Next: add this run to what publishes a release: build the compiler with `-bc safe`, then run `sema` and `build`
  with it over `std`, `apps` and `examples`, with `--os linux` and `--os windows`, in both configurations, and the
  suites of `tests/errors`.
- Done when: the publication refuses a release for which this run did not pass.

### std.compiler.099 — Run on Windows the start of an object that a C program holds

- Tags: #test #validate #language #windows #compiler
- Evidence: an object or a static library made without an interface gives its `#init` and its `#drop` to the linker in
  `.CRT$XCU` and `.CRT$XTU`. On Linux the sections are read back, the linker of `swc` makes a program that lists each
  function once, and its start and stop code was run there with other functions in the lists. The program itself never
  ran on Windows, and `link.exe` never read such an object.
- Evidence: the C library is expected to call `.CRT$XTU` when it is linked with `/MT`; nothing here checked it. Whether
  `#drop` runs with `/MD` is not known.
- Next: in a developer prompt, with this `lib.swg`:

  ```swag
  #global public
  var total = 5
  #init { total = 42 }
  #drop { Swag.print("dropped\n") }
  #[Swag.CallingConvention(.C)]
  func count()->s32 => total
  ```

  and this `main.c`:

  ```c
  #include <stdio.h>
  int count(void);
  int main(void) { printf("%d\n", count()); fflush(stdout); return 0; }
  ```

  run `swc build -f lib.swg -ak static-library -bc release -od .`, `cl /MT main.c lib.lib /Fe:main.exe`, then
  `main.exe`. It must print `42`, then `dropped`, once each. Do the same with `-ak object` and `lib.obj`, with
  `-bc safe`, and with `/MD`. Then run the test file `pe.linker.swg` of the module `compiler`, which starts such
  programs on Windows.
- Done when: the four runs with `/MT` give both lines, and the reference says what `/MD` does with `#drop`.

### std.compiler.102 — Accept the sort of values that hold an array of owners

- Tags: #bug #safety #language #compiler
- Evidence: `Array!{Item}.sort(...)` where `Item` has a field `[3] String` is refused with `sanity_err_borrow_escape` in
  `slice/sort.swg:53`, `buffer[j] = #relocate buffer[j - 1]`: the analysis says that `value`, a local just above, escapes. The
  same `Item` with one `String` instead of the array is accepted and sorts well. `StrictFinding` sorts numbers instead.
- Next: see what the marks of `#relocate` say of the elements of an array field, which seem to be missing.
- Done when: a case of `tests/sema` sorts such values, and nothing of `tests/sanity` is lost.

### std.compiler.108 — Format long lines in linear time

- Tags: #optim #compiler #tooling
- Evidence: `swc format` of n statements `a += 1;` on one line takes 0.7 s for 10,000 and 12.6 s for 40,000. A chain of 2,500
  calls `.f()` takes 0.6 s, and one of 1,250 takes 0.2 s.
- Evidence: an enum takes a linear time, but not a `switch` with a case for each of its values: `swc sema` takes 0.14 s for
  5,000 values and 0.9 s for 20,000.
- Next: measure where the formatter reads the whole line again.
- Done when: twice as many statements take about twice the time, up to 100,000.

### std.compiler.109 — Bring the last quadratic shapes of the semantic pass to a linear time

- Tags: #optim #compiler
- Evidence: `overloadset.swg` finds the functions of a long list by the type of their first parameter. A name where it
  does not help still has each call look at each function. On 2026-12-24, `swc sema -j 1` on a loaded machine, for n
  functions and n calls:

  | Functions | 1,000 | 2,000 | 4,000 | 8,000 |
  | --- | --- | --- | --- | --- |
  | Told apart by the first parameter | 0.08 s | 0.11 s | 0.10 s | 0.35 s |
  | Told apart by the second parameter | 0.8 s | 3.4 s | 7.7 s | 50 s |
  | Methods | 0.3 s | 1.2 s | 5.5 s | 26 s |
  | Calls that only a conversion accepts | 0.3 s | 0.8 s | 3.6 s | 12 s |

- Evidence: with 400 functions, the second and third lines take less than 0.2 s. In the sources of `runtime`, `std`,
  `apps`, `examples` and `reference`, no file declares more than 30 functions of one name.
- Evidence: a body where n statements such as `if h.p0 == null { return 0; }` each prove a fact takes 0.4 to 0.6 s for
  6,000, 1.1 to 1.9 s for 12,000 and 6 to 8 s for 24,000: each branch copies the set of facts.
- Next: nothing until a real program has such a shape. Then choose the argument that tells most functions apart, and skip
  the receiver of a method.
- Done when: each of these shapes takes about twice the time for twice as many items.

### std.compiler.112 — Compile the runtime files instead of copying them

- Tags: #refactor #dedup #compiler
- Next: check whether the semantic layer can now accept the embedded `runtime/*.swg` for programs
  without a host, replacing `runtime/runtimesource.swg`.
- Done when: number text, argument splitting, test selection and Linux fault reporting each have one
  source.
- Evidence: the compiler embeds the real runtime files and still carries hand copies of parts of
  them.
- Related: std.compiler.111

### std.compiler.113 — One test selection rule

- Tags: #bug #refactor #dedup #test #compiler
- Next: share the file and tag filter between the driver and the semantic layer, with one table test
  also run against the runtime.
- Done when: the default exclusion of `integration.*` is stated once per language side.
- Evidence: four filters exist and only two apply that default.

### std.compiler.114 — Use Core CRC-32 for type and PDB checksums

- Tags: #refactor #dedup #compiler
- Next: replace the bit loops of `semantic/types/info.swg` and `backend/native/pdb.swg` with
  `Hash.Crc32`.
- Done when: emitted values are unchanged, pinned by a test.
- Evidence: both compute bit by bit what Core computes by slices.

### std.compiler.117 — Share the dependency scheduler

- Tags: #refactor #dedup #design #concurrency #compiler
- Next: evaluate `Core` `TaskGraph` for `functionqueue.swg` and `groupschedule.swg`, cycles
  included.
- Done when: one scheduler remains, or the difference that forbids it is documented.
- Evidence: both carry their own queue, condition and longest-chain priority.

### std.compiler.118 — Limit the parsers that restate the language and Markdown

- Tags: #dedup #test #doc #conformance #markdown #compiler #tooling
- Next: compare the documentation Markdown with the Gui one, and test the documentation and editor
  highlighters against the lexer on numbers and nested comments.
- Done when: a shared parser or a conformance test prevents drift.
- Evidence: Markdown is parsed twice and Swag is scanned outside the lexer.

### std.compiler.119 — Fold the last private hashes of the compiler

- Tags: #refactor #dedup #compiler
- Evidence: `mixHash` and `hashItems` of `ir/codehash.swg` serve the optimizer and the machine code since 2026-12-26. Three
  places still write their own mix: `lanepacker`, `strict/values/memory` and `strict/memory/graph`.
- Next: profile each one before the shared mix replaces it, once no other work changes these files.
- Done when: the shared mix serves the places that lose nothing with it, and the others say why they keep theirs.

### std.compiler.110 — Stop a Windows test on a fault of the processor

- Tags: #bug #crash #test #windows #compiler
- Evidence: a test program that `swc` builds for Windows ends with `0xC0000005` on a read of address 16, inside
  `Swag.catchPanic` or not: no handler runs. `native/runtime/allocator_stale_access.swg`, in `safe`, ends the
  whole `native` suite this way. On Linux `Fault.handle` of `runtimesource.swg` sends the thread to the routine that
  stops the program, which `catchPanic` catches.
- Evidence: the published release 0.1.1200 has the same limit. The three cases of that file that fault are skipped on
  Windows since 2026-12-25, by the choice of the owner.
- Next: register a vectored exception handler at the start of a test program, which does with the registers of the
  Windows `CONTEXT` what `Fault.handle` does with those of the Linux signal.
- Done when: a Windows test stops on such a fault, and those three cases run on Windows again.
- Related: std.compiler.017, std.compiler.036

### std.compiler.120 — See that a function of another module always fails

- Tags: #feature #safety #language #compiler
- Evidence: `python tools/tool.py unittests workspace` fails on
  `verify_expectations/tests/cases/functional/lifecycle_summary.swg:125`: `unittest_err_not_raised`. The helper
  `depUafAlwaysFailForReset` is in `api_static_provider`. The same functions in one module are reported; a callee that
  fails on some paths only is not, which is what a caller of the other module seems to see.
- Next: compare what the summary of the callee says about its success path inside its module and in an importer.
- Done when: the workspace suite passes.

### std.compiler.121 — Refuse every time a constant made from the digits of an address

- Tags: #bug #safety #language #compiler
- Done: the data of the second evaluation is at a chosen distance from that of the first (`Interpreter.standApart`). A
  constant made from the address of a text or of a variable is refused every time.
- Evidence: an evaluation that asks the system something is not made twice, since the clock or a file can change. This
  counts the allocator, which asks for pages: `#run { return cast #wrap (u8, cast(u64, Memory.alloc(64)) >> 4) }` is
  accepted, and its value changes with each build.
- Next: tell the calls that only ask for memory from the others, and give the blocks of the second evaluation other
  low bits too.
- Done when: this constant is refused, and a `#run` that reads the clock still works.

### std.compiler.123 — Stop a script with a window on Ctrl+C on Linux

- Tags: #bug #ui #linux #compiler
- Evidence: on Linux, a script with a window run as `swc script.swgs` (flappy) keeps running after `SIGTERM` and after
  `SIGINT`: the process catches both and only `SIGKILL` ends it. Releases 0.1.1200 and 0.1.1201 behave the same.
- Next: find which handler takes the signals (`/proc/<pid>/status` shows them caught) and what it does with them
  while the program of the script runs.
- Done when: Ctrl+C and `SIGTERM` end a running script with a window.

### std.compiler.126 — Let the borrow check judge what a call does, not how its body is cut

- Tags: #bug #safety #compiler
- Evidence: the ordinary borrow check (`sanity_err_borrow_*`) misses a case with the shape of `Array.grow` on master, which calls `reserve`,
  which only calls `realloc`. When `grow` calls `realloc` itself, `while try packets.next(source, ref packet)` of `video/src/decode/mpegts` is
  refused, and rightly: `next` ends the payload that the last packet still shows.
- Evidence: when `String.opPostCopy` stores its new block without a call of `reserve`, `strongest = strongerLine(strongest, line)` in
  `apps/modules/swagscope/src/viewers/odt/table.swg` is refused, though a copied string shows nothing of its source.
- Decided: `Array` and `String` keep the shape that gives no error, and nothing else is done here: the strict checker replaces this check at the
  last step of the migration (design.safety.004).
- Done when: the strict checker replaces it, or both cases have the right answer whatever the shape of the callee.
- Related: design.safety.004, design.safety.008

### std.compiler.132 — Keep shader types and resource effects through binding and live replacement

- Tags: #feature #test #safety #gpu #api #compiler
- Evidence: named compute shaders over the portable 128-byte push budget can carry a storage
  variant alongside their original typed record. Compiler fixtures validate nested host padding,
  dynamic indexing, specialization and strict floating point in both entries with spirv-val.
  Named dispatch and draw can also check the expected entry stage before compiling a pipeline.
  Fixtures cover generic entries and diagnostics at the caller's shader argument.
- `Swag.Shader.link(vertex, fragment)` checks a named pair before recording. It compares assigned
  locations and emitted numeric family, width, lane count and array length, and diagnoses incompatible
  fragment interpolation. Field renames and extra vertex outputs are allowed. The typed variant
  also checks push types. Native and JIT fixtures verify interface mismatches and source locations.
  The linked pair feeds pipeline descriptions and Canvas draws, including the named fullscreen draw.
- Preserve the strict floating-point contract through helpers. Release compilation can contract a
  permissive helper in `semantic/function.swg` before it is inlined into a `Shader.StrictFloat32`
  entry. `ir/device.swg` applies `NoContraction` after inlining and cannot recover the rounded
  product. A release fixture should compile strict and permissive entries that both call the same
  helper containing `a * b + c`. Inspect the SPIR-V for separate operations and `NoContraction`
  in the strict entry and preserve the permissible contraction in the other entry. Include nested
  helpers and an explicit `Swag.fusedMulAdd`, which must remain a fused operation.
- Before enabling transitive strict propagation, preserve the native oracle for existing shaders.
  A prototype at `ed2d155159` validated its SPIR-V but changed results in ten Pixel placement
  fixtures. Those cover gray convolution, float/packed/wide grayscale, wide histograms, 16-bit alpha
  updates and conversion, pixel format conversion and two weighted image paths. Start with Gray8
  `GaussianBlur3x3Light` at byte 50 of a 7 by 9 image and the RGBA8 full-strength premultiplied
  grayscale sweep at byte 72. Move required rounding or fusion into explicit shared expressions.
  Require the existing CPU and GPU parity fixtures to pass with their original expected values,
  and verify shader cache compatibility before enabling the new optimizer path.
- Next: extend known-stage checks to typed attachment formats and task and mesh interfaces, and
  preserve the last working pair through compatible and incompatible graphics reloads.
- Describe stage, root parameter roles, field offsets, sizes, strides, formats, mutability,
  specialization, capabilities, workgroup and source locations. Infer actual read, write, atomic and
  unknown effects per reachable resource through specialized callees. Produce host packing and SPIR-V
  layout from the same description. Check vertex/fragment locations, types, interpolation and attachment
  compatibility when known.
- Preserve a checked dynamic path for Prism and raw shader records. In
  std/modules/gui/src/canvas/liveshaders.swg compare root layouts by role even after a rename. Allow
  compatible renames. Reject reordered same-sized incompatible fields, report the first difference and
  retain all previous pipelines on failure. Invalidate affected cache entries and track transitive source
  dependencies.
- Done when: wrong stage, missing resource, wrong format and unrelated same-size arguments fail before
  submission. Static calls point to the source argument. Dynamic and hot reload tests exercise both
  compatible and incompatible layouts, including a changed loaded helper.
- Related: design.gpu.014, design.gpu.015

### std.compiler.133 — Compile an independent parallel loop to native code and SPIR-V

- Tags: #feature #test #safety #concurrency #gpu #language #compiler
- Evidence: generated one-dimensional transforms accept one or two contiguous inputs of u32 or
  strict f32, with a separate output and bounded scalar and local expressions. The runtime
  checks overlap with each read-only input. Tests compare emitted kernels with native bodies.
  Forced s32 maps accept one immutable input and an optional scalar, or two immutable inputs.
  They use signed literals and immutable constants with bitwise operators and explicitly wrapped
  addition, subtraction and multiplication. Fixtures compare signed extremal values and overflow
  bits on SoftGpu and Vulkan software and check that the SPIR-V preserves the literal bits.
  Unsigned SIMD copies and bitwise maps use the existing U32x2, U32x3 and U32x4 aliases with
  eight-, twelve- and sixteen-byte storage strides. Three-lane buffers use scalar storage with
  four-byte alignment and limit the active range to `U32.Max / 3` elements. Both engines accept a
  borrowed const mask or an immutable by-value snapshot, evaluated once in capture order and
  retained through the synchronous join. Strict F32x2, F32x3 and F32x4 maps accept copy, addition,
  subtraction and multiplication. Fixtures verify separate rounding, signed zero, adjacent
  three-lane elements and all three required device controls.
- Forced scalar `u32` and `f32` maps can call a direct same-file helper with one or two positional
  arguments and a result of that type. The compiler resolves the normal symbol before expansion,
  evaluates each argument once in order, and checks one return expression over parameters, literals
  and up to eight earlier immutable scalar bindings. Initializers and the result share a 32-node
  expression budget. Tests verify checked and wrapped arithmetic, rejected effects, and one SPIR-V
  computation for a value read twice. Float arithmetic requires `Swag.StrictFloat` on the helper. Fixtures
  compare bits for non-fused products, signed zero, subnormals and partial rectangular groups.
  Same-file scalar helpers can call other verified helpers. The compiler resolves each overload,
  tracks up to four active callee bodies and allows at most 16 calls per generated kernel.
  Checks cover forward declarations, arithmetic contracts at each level, call order and cycles.
  Expand to additional scalar and vector types.
- Reuse native range scheduling and backend/spirv. Evaluate bounds and captures once. Classify
  specialized calls, mutable aliases and effects. Admit contiguous scalar and vector arrays, immutable
  scalar captures and disjoint indexed updates. Prove or guard overlapping byte ranges with checked
  arithmetic. Permit a[i] updates where independent. Diagnose proven cross-iteration conflicts such as
  reading a[i-1] while writing a[i]. CPU parallel execution cannot repair a race.
- Keep opaque calls, allocation, I/O, thread context and per-iteration failure on the existing CPU path
  when legal. In forced GPU mode name the offending capture or call chain. Preserve u64 indices, nonzero
  bases, inclusive bounds and overflow semantics. Split oversized dispatches or reject the target.
  Generate a logical bounds guard. A zero domain emits no device work. Keep interpreted execution
  explicit about unsupported forced targets.
- Done when: native, JIT, semantic failure and SPIR-V tests cover empty, singleton, group size ± 1,
  nonzero starts, large logical offsets, alias guards and nested calls. The portable example builds
  without importing Gpu. Forced GPU runs on hardware and Auto on CPU agree exactly for integer cases.
- Related: language.parallelism.014, language.parallelism.015, language.parallelism.019,
  std.compiler.132, std.compiler.134

### std.compiler.134 — Lower logical grids and verify collective participation

- Tags: #feature #safety #concurrency #gpu #language #compiler
- Evidence: Swag.grid2 and Swag.grid3 have typed coordinates and a row-major index for CPU and GPU.
  Volume transforms can read one disjoint u32 or strict f32 input at the same voxel index and
  use an optional scalar value. A strict f32 volume can also read two immutable inputs at the
  same index. Tests exercise odd extents on all axes, shared sources, rejected output overlap,
  and validation of strict floating-point controls. Rectangular transforms
  can read the center or an immediate neighbor with clamp, wrap, mirror or
  constant boundaries. Native code accepts general offsets. The generated kernel guards each output
  coordinate and restricts neighbor reads to the disjoint immutable input. Tests cover partial
  workgroups, singleton axes and proof-based barrier divergence through helpers. Strict scalar f32
  transforms support a direct read or immediate clamp, wrap, mirror and constant reads in forced
  GPU mode. The constant can be a literal or value capture and preserves the sign of zero.
  Fixtures compare native and SoftGpu bits and verify Vulkan capability rejection. Forced
  u32 and strict f32 Grid2 maps support two immutable inputs with separate border rules and
  literal constant fallbacks. Input views may overlap each other. The runtime guards both
  against overlap with the output and checks extents before probing a device.
- Next: verify current border fixtures on the physical matrix, extend tested subgroup and masked
  workgroup collectives, and preserve the numeric contracts when adding reusable stencil tiles.
- Guard logical output coordinates before access. Support clamped, periodic and constant neighbor views
  without clamping writes. Preserve raw globalInvocationId semantics for explicit shaders. Check barrier
  uniformity through helper calls. For partial groups require all lanes to participate with masked memory
  operations and neutral values where proven safe. Reject unsupported divergent collectives. Keep
  explicit local sizes observable by group algorithms.
- Done when: coverage counters show one write per cell for odd and exact group extents in each dimension.
  Empty grids launch nothing. CPU and SPIR-V agree on all border modes. Negative tests reject a barrier
  behind a divergent return, including in a helper.
- Related: std.compiler.133, design.gpu.015, std.pixel.061

### std.compiler.135 — Optimize portable kernels under an explicit numerical contract

- Tags: #optim #validate #memory #gpu #simd #compiler
- Evidence: the Pixel batch composes adjacent gamma and contrast lookup tables with exact byte
  parity. The image benchmark compares the same crop, resize, color pair and histogram through
  resident and eager placement. It reports first-to-output and warm percentiles, validates every
  resulting pixel and histogram bin, and records the resident transfer counts.
- Next: collect both physical measurements and compare the Coral stencil using design.gpu.016. Fuse adjacent
  pointwise passes only with identical domains, compatible rounding and no observable intermediate, alias
  conflict, atomic effect or required synchronization.
- Compare native vectorization against the pool baseline. Try shared tiles with halos for stencils and a
  bounded choice of group shapes only for independent kernels. Keep boundaries between dependent pressure
  iterations. Key tuned choices by code, layout, specialization, capabilities, device and driver. Tune on
  isolated inputs without replaying visible effects.
- Preserve overflow, bounds, NaNs, denormals, FMA policy and operation order required by the source.
  Require explicit permission for reassociation, relaxed precision or compact storage with wide
  accumulation. Disable unsupported variants and report why.
- Done when: optimized and unfused fixtures meet their numerical contracts, ineligible transformations
  have rejection tests, and measured end-to-end improvements include compilation, transfer, memory and
  synchronization costs. Retain the simpler path when tuning loses.
- Related: std.compiler.134, language.parallelism.021, design.gpu.016

### std.compiler.136 — Say when a hook that captures a local is released before the local ends

- Tags: #safety #diagnostic #compiler
- Problem: a closure that captures a local by reference, stored in the event hook of a view and removed before the local ends, is refused with `sanity_err_borrow_escape`
  once other code reads the view in between. The close test of `apps/modules/swagscope/tests/cases/integration/viewercontrols.swg` met it with
  `host.surface.wnd.view.hookOnEvent = func|ref closing|(_, evt)->bool`, and keeps its count in a block of its own since then.
- Next: reduce it to one file, then decide between accepting a hook that the same function removes on every path, and a help that names the block of its own as the fix.
- Done when: the reduced case is accepted, or its message says what to write.
- Related: design.safety.008

### std.compiler.137 — Explain an intermittent refusal of a test build over an address

- Tags: #bug #compiler #test
- Evidence: on 2a893112de, a safe Windows batch of 32 `swagscope` test files (`swagscope-12` of the watch pass of
  2026-12-29) failed to build once with `cmd_err_native_artifact_refused`: `expression needs a compile-time value, but its
  result is a number made from an address, which is only known when the program runs`. No file or line is given.
- Evidence: the same files built and passed (191 tests) twice on the same commit and once on aea99edfca.
- Next: give the refusal the location of the expression, then repeat the batch until it fails again.
- Done when: the cause is fixed, or the message names the expression that it refuses.
- Related: std.compiler.121

### std.compiler.140 — Report a view that a trusted module keeps through a union case passed to a method

- Tags: #bug #compiler #safety
- Evidence: `python3 tools/tool.py clauses pixel` did not report that `Painter.bindRenderTarget` puts `tgt` in
  `commandBuffer`, through `putCommand(.BindRenderTarget{tgt, paintAlpha}, true)`, which writes the `CommandOp` union into a
  slot of the list. A strict caller could read a target that ended from the recording. The clause is now written by hand, as
  the ones of `captureBackdrop` and `tryCopyTargetRegion`: the tool reported the last one only once its callee said it.
- Evidence: the same shape in one strict source, with a `*s32` and a private method that writes through a pointer to the
  slot, is refused without the clause, so the cause is not the union alone.
- Next: reduce `putCommand` under tests/strict with a union that has a case with an owner and a write through `last.op`.
- Done when: the clause check reports the missing `keeps` of such a recorder.

### std.compiler.141 — Accept the values that strict code still refuses after the text filter and dynamic storage fixes

- Tags: #bug #compiler #safety
- Evidence: an object that a function makes (`var filter = Text.NameFilter.create("a")`) and hands to a method with
  `where ends any T` beside a second argument is still refused, although its fields only show constants or nothing: what a
  function returns is taken to show anything.
- Evidence: with `#global #[Swag.StrictSafety]`, core's test `collections/dynamicstorage.swg` is refused at `insertAt` and at
  a read of `copied`, after `add` of a view of a `#[Swag.DynCast]` struct to an `Array` and to a `StaticArray` (`values` shows
  storage that `add` ended). The same sequence in a module that imports core is accepted.
- Evidence: with the mark, `core/src/text/namefilter.swg` has ten refusals of its own, over borrowed arguments and `keeps`
  of `any RegExp` without an `apart from` clause.
- Evidence: strict `core/src/slice/treat.swg` refuses generic `Slice.map`, `reduce` and `fold` instantiations where callbacks
  return one of their arguments, despite clauses relating results to their input values and callbacks. The existing
  instantiations are in `core/tests/cases/functional/clauses.swg`.
- Next: reduce the `dynamicstorage` refusal and the generic callback-return case in the modules that compile these definitions.
- Done when: each case is accepted, or its message says what to write, and the two core sources are marked.

### std.compiler.142 — Specialize dispatch through immutable instruction records

- Tags: #optim #compiler
- Evidence: `vm` still runs Safe faster than Release in several paired series. Padding the byte dispatch table to
  remove its range branch did not speed it up. A source probe that dispatched on the record index and made the selected
  record's operands constant ran in 436 ms in Release and 495 ms in Safe. The ordinary Release witnesses ran in
  568 and 555 ms, and ordinary Safe ran in 524 ms, with identical output on the same core.
- Evidence: zero-extending the known nonnegative immediate fields of the benchmark ran in 495 ms on core 4. The
  Release witnesses ran in 533 and 538 ms, and Safe ran in 512 ms. Testing the record index and selecting the
  extension on every turn cost 915 ms. Each result had the same checksum. Release still allows unchecked indices to
  reach other memory, so a bound on the actual record index is required here.
- Next: prove the byte selector and the other fields come from the same immutable record. Track which indices the
  dispatch can reach, including targets from immediate fields and returns to a saved index. Try specialization on the
  source record index with a small bound on copied code. Keep the original dispatch for indices outside a proven range.
  A pass that did this for `vm` alone was removed: it reached no other program. A new one must also reach the dispatch
  loops of the applications and the standard modules.
- Done when: both modes retain the correct case and operand reads over the full input domain and the new dispatch gives a
  repeatable gain with the checksum and fallback paths verified.

### std.compiler.143 — Decide what two private methods of one name mean in two files of a type

- Tags: #bug #compiler #language
- Evidence: the reference grants a private member to every file that implements its type (`002_009_visibility_and_exports`).
  Two files of one module can still each write `private mtd one(_: u32)->s32` in an `impl S`: the program compiles, and each
  file calls its own. When one of them is renamed or removed, the calls of its file go to the other one without a word. The
  same two methods without `private` are refused with `sema_err_already_defined`.
- Evidence: the strict memory checker had two such `isHandedOver` methods, one for the number of a parameter and one for a
  region. Both take a `u32`.
- Next: choose between refusing the second declaration and stating in the reference that the file comes first.
- Done when: the reference and `declareUnique` say the same thing, with a test of two files.

### std.compiler.144 — Check generic slice copies and effects in their defining module

- Tags: #bug #compiler #safety
- Evidence: marking `core/src/slice/places.swg` strict refuses generic `copyElements` for `ValueMapEntry` because a nested
  value view remains after assignment, and for `Option` because `target` needs `keeps source.help`. `initSlots<String>`
  also refuses `Swag.init` on a raw slice because the checker cannot prove each object's lifetime starts once.
- Evidence: the same pass reports `Array.add` as taking any lock in functions that never lock across generic core call sites.
- Next: reduce one generic copy, one `initSlots` call and one `Array.add` effect under `tests/strict`; establish the intended clauses or checker rule before marking the source.
- Done when: each reduced valid use is accepted and invalid lifetime/effect cases remain refused.

### std.compiler.145 — Locate a fault of optimized code where the source makes it

- Tags: #bug #compiler #tooling
- Evidence: a script whose function reads a null pointer stops at the line of its caller with `-bc safe`, the line of the
  function with `--optim-level 1`: the optimizer inlines the function and the panic keeps the place of the call.
- Evidence: a test executable whose `#premain` reads memory that it does not own reports `error: memory access violation`
  without a place with `-bc safe`, and with `file:line:column` with `--optim-level 1`.
- Evidence: the former `release-safe` did the same. The removed `devmode` configuration located both.
- Next: keep the place of an instruction through inlining, and find why the fault of `#premain` loses its place.
- Done when: both faults report the same place at every optimization level.
