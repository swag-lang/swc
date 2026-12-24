# Compiler Module Backlog

This file owns `swc`, the Swag compiler: the module `std/modules/compiler` and the program
`tools/compiler/swc`. Its design and its contracts are in
[docs/design/compiler/README.md](../docs/design/compiler/README.md).

### std.compiler.003 — Report where a syntax error came from

- Evidence: `parser_err_expected_token` and its family can say what was being parsed, in their `{because}` part.
  This module never fills it. The 91 sources of `tests/errors/{lexer,parser}` pass without it.
- Next: find the places of the parser where that fact helps, such as an argument list or a generic argument
  opened many lines above, and give it there.
- Done when: a source of `tests/errors/parser` checks the fact for each of these places.

### std.compiler.009 — Pass every module of the test workspace, and hold all native libraries

- Evidence: `python3 tools/tool.py linux-tests workspace --build-cfg release` passes the 40 modules of
  `tests/workspace` on Linux.
- Evidence: a plain `swc test` of `runtime_context_dynamic_consumer` fails, and is not meant to pass. The test needs the
  path of a library that must be built first, `--dynamic-runtime-library=<path>`. `linux-tests workspace` and
  `linux-tests dynamic-library` build it and give the path.
- Decision of the owner: a library that a program loads itself shares the context of the program. The reference states
  it, and `runtime_context_dynamic_consumer` checks it.
- Evidence: a workspace never writes an interface, as its programs take the sources, so `--import-api-module` only finds
  one that `--export-api-dir` put in the output directory of the standard library.
- Evidence: the modules give the same results in `devmode`, and under Wine 9 with the compiler for Windows.
- Evidence: a program for Windows holds COFF objects and archives of clang, and uses import libraries. Nothing has tried
  the static library of C of MSVC (`libcmt`, `libucrt`) yet, nor objects of `cl.exe`. An object that has thread-safe
  local statics or type information needs that library, and a machine without it gets the name of the missing symbol.
- Next: try the objects of `cl.exe` on Windows.
- Done when: `tests/workspace` passes on both systems, and a program holds an archive made by `cl.exe`.
- Related: platform.portability.003

### std.compiler.011 — Describe programs to a debugger

- Evidence: with `--debug`, gdb shows the parameters, the locals, the blocks and the globals of a Linux program, in
  `devmode` and in `release`. `winedbg` shows the same values from the `.pdb` under Wine 9. `lld-link` makes a `.pdb`
  with these records from a COFF object. Visual Studio has not opened one.
- Evidence: a debugger that changes a local variable changes a copy, and the program keeps its own value. A block of a
  `.pdb` is one part of the code, so a name can show in code that the optimizer moved between two parts of the block.
- Evidence: `llvm-readobj --codeview` stops on the lines of a COFF object, because it accepts one table of lines for
  each symbol and ours all refer to the section. The linkers accept them.
- Next: open a program in Visual Studio. Refer to the symbol of each function in the lines of an object.
- Done when: Visual Studio shows the variables of every type of the language.

### std.compiler.012 — Reach the speed of the best native compilers

- Evidence: with `-bc release`, on a loaded machine with interleaved runs, 21 small kernels (filters, codecs, hashes,
  searches, pixels) take, as a geometric mean, 0.59 times the time of clang 18 `-O2`, 0.88 times that of clang
  `-O3 -march=x86-64-v3`, and 0.98 times that of the best of clang and gcc with these options. The largest gaps with that
  clang are a search with three tests per byte (292 against 120 ms), Adler-32 (35 against 18), a DCT (30 against 18) and a
  running sum of floats (50 against 40).
- Evidence: in `bench/codegen-benchmark`, the kernels on vectors and matrices are level with the best C compiler or
  ahead of it, but for `matmul` (218 against 196 ms) and `sieve` (1961 against 1783). Transposed: 589 against 1572 ms;
  `saxpy`: 73 against 796 ms.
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
- Next: `return a.isSet ? a : T{...}` builds the value in the result, copies it to the stack, then back. Remove both
  copies when nothing writes to either place between them.
- Next: raise `MaxOnlySize` of the inliner from 400 to 1000. It removes 0.7% of these instructions and adds 0.15% to the
  size of `swc`. Times, applications and suites were not checked.
- Next: take the largest gap first, and add the transformation that closes it. Measure with the runs of the compilers
  interleaved: one measure on a loaded machine is wrong by up to 40%.
- Done when: each program of `bench/codegen-benchmark` runs within 10% of the time of the best C compiler, or an entry
  of this file explains the gap.

### std.compiler.013 — Compile the sources of a module in parallel

- Evidence: the driver reads, lexes and parses the sources of a module on `Core` jobs, with the same
  output for any number of workers. Its scaling was only measured on a loaded machine. In the semantic
  pass, threads share the judgments of the values and of the views. The bodies stay on one thread, and take the
  largest part: with four threads in devmode, 3.1 of 4.2 s for `swagcapture` and 6.4 of 10.0 s for `swagscope`.
- Evidence: `swagscope` in devmode lowers 78570 bodies, and most of them change little of what they share: 10 % add
  a type, 1 % a description of a type, 10 % a name, 13 % a function, 31 % a symbol, and 54 % some data. Those that add
  nothing but data are 63 % of the bodies, but take only 21 % of the time. So it is not enough to give the threads the
  bodies that are alone: the ones that add something must run beside the others too. `swagcapture` gives the same shares.
- Evidence: lowering the bodies takes 9.3 s of the 18.5 s of the semantic pass of `swagscope` in devmode with one thread.
  The optimizer that follows is not in the way: its order lets four threads do four times the work of one, by a
  simulation on the size of the functions. In devmode the processor time of a build is the same with 1, 2 and 4 threads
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

### std.compiler.016 — Bound the recursion that a source can ask for

- Evidence: the parser of this module stops at `ParseOptions.maxNesting` with `parser_err_nesting_too_deep`,
  and its default fits a 512 KiB stack. A chain such as `a + a + a` is read by a loop but still makes a
  tree as deep as it is long, which a later pass walks. A declaration with a `#fwd` parameter is
  parsed twice, so nesting them doubles the work at each level.
- Next: bound the depth of the passes that walk the tree, and parse a nested `#fwd` declaration a
  bounded number of times.
- Done when: sources with a million nested or chained constructs of each kind end with a diagnostic
  in every layer, on a thread with a 512 KiB stack.

### std.compiler.017 — Finish the validation of the x64 JIT on Windows

- Evidence: on Windows 11, the tests of the module pass in release and in `devmode`, and the suites of
  `tests` give the same results as on Linux but for the points below.
- Evidence: `safety/value_borrow_allocator.swg` fails on both systems: the expected `safety_err_runtime` does
  not come.
- Evidence: a source that its `#global if` leaves out counts as passed, so the two systems cannot be compared by
  their totals.
- Next: correct `value_borrow_allocator.swg`. Then let the suite count apart a source that its `#global if` leaves
  out.
- Done when: the same sources pass on both systems, and a debugger shows the callers of a function of the JIT.

### std.compiler.024 — Run long compile-time evaluations as machine code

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

### std.compiler.025 — Keep the semantic pass linear on large bodies and large overload sets

- Evidence: 4000 functions of one name take 5 to 7 s, because each call tests every candidate. A chain such as
  `p != null and q != null` copies the array of proven facts at each step: 1500 pointers took 0.67 s. The other
  shapes tried, up to 4000 items in one body, take about 100 ms or less in this pass.
- Next: index the candidates by the type of their first parameter, without losing the ones that a conversion
  accepts. Then store the proven facts as a list that branches share, with the place where each one starts.
- Done when: both programs cost twice as much for twice as many items, with the same overloads and messages.

### std.compiler.029 — Bring the analysis of the views under a tenth of the semantic pass

- Evidence: the analysis adds 14 % to the instructions of the semantic pass on `core` and `pixel`, and 18 % on
  `gui`. Without the summaries of the calls, it adds 8 to 9 %, but finds 81 of the errors that
  `tests/sanity` expects in place of 243. It took 57 % on `gui` before the first corrections.
- Evidence: no function is slow by itself on `gui`. The 100 slowest of 20000 take a third of the time, and the
  time goes to the blocks that are visited again, five times in the large functions with loops.
- Evidence: in devmode, the analysis takes 14 % of the time of the semantic pass of `swagcapture` with one thread and
  16 % of the one of `swagscope`, then 10 % of both with four. The functions that call each other stay on one thread.
- Next: skip a function that neither stores nor returns an address. Then visit again only the instructions that
  depend on a fact that changed, in place of the whole block. Generic instances with the same code can share
  one summary.
- Done when: the analysis adds less than 10 % on `core`, `pixel` and `gui`, with the same reports.

### std.compiler.030 — Shorten the first run of a script

- Evidence: on four threads, the first run of a script that imports `core` and prints one line takes 32 ms once
  the syntax of the modules is in the cache. A script that opens a window starts with the functions that others
  used, while the rest is compiled. After a change, `examples/scripts/chess.swgs` runs after 0.45 s and draws
  its window after 0.8 s; 0.25 s of this are its own work. The lowering of the first part takes 0.33 s on one
  thread. The very first script of a set of modules still waits for all of them: 2 s for `chess.swgs`.
- Next: make the lowering of the first part cheaper.
- Done when: the window of `chess.swgs` is drawn less than 500 ms after a change.
- Related: std.compiler.024

### std.compiler.034 — Decide the tolerance of the second lossy pass of JPEG 2000

- Evidence: the test of `std/modules/pixel/tests` in `image.exr.j2k.swg:29` accepts a relative distance of
  1e-3 after a second lossy pass. In a release executable, one sample of 1360 is at 1.27e-3. In devmode, where no
  multiplication is fused, the largest distance is 0.954e-3, which nearly reaches the tolerance already.
- Next: compute the distance that the quantization of this pass allows, then set the tolerance from it, or find the
  product whose fusion moves the sample.
- Done when: the native tests of `pixel` pass in release, with a tolerance that has a stated reason.

### std.compiler.035 — Record the last golden images with `swc`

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

- Evidence: `swc suite -d tests/<suite> -bc release` passes every source of `jit`, `sema`, `errors/sema`,
  `errors/native`, `sanity` and `native` on Linux, and those of `safety` with `--tag Swag.AllocatorSafety`, which the
  allocator needs in release. Windows has not run them since the last sources were corrected.
- Evidence: an executable for Windows whose constants replace more than the two low bytes of an address asks to stay at
  its base address, without `.reloc`. No such program has run on Windows: `union_constant_relocations` is one.
- Next: run the suites on Windows with `-e native` too.
- Done when: the suites of `tests` pass on both systems, or each source left has its reason in the design document.
- Related: std.compiler.009

### std.compiler.037 — Store the large constants that are almost all zeros once, or not at all

- Evidence: the constants of `swagscope.exe` had 54.7 MB in release, mostly zeros. They were the default values of large
  structs, written whole again for each struct that holds one. Nested copies are now left out, and long runs of zeros are
  not stored: `.const` has 12.3 MB, and the file 39.2 MB, when `swc` makes it on Linux.
- Next: compare the time that `swagscope` takes to start on Windows, before and after.
- Done when: the start of the program is not slower.
- Related: std.compiler.020

### std.compiler.044 — State what a foreign function without a borrow summary does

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

- Evidence: a cast to a pointer, an index on `[*] T`, a pointer arithmetic, a read of the other member of a union, a
  raw copy and a foreign call can all break memory, and nothing common marks them. The `GAP` comments of
  `tests/safety/corpus` show programs of this kind that are accepted.
- Next: list these operations in `std`. Sort them in three groups: proven, checked by the code around, or trusted.
  Then choose the marker, and the condition that each operation asks for. [Rust separates the two
  roles](https://doc.rust-lang.org/reference/unsafe-keyword.html): stating a condition, and stating that it holds.
- Done when: an operation that nothing proves needs the marker, and its diagnostic names the missing condition.
- Related: std.compiler.044, std.compiler.047, language.design.055, language.design.067

### std.compiler.047 — State what a program without unchecked operations cannot do

- Evidence: the pages `013_002_safety.swg`, `013_003_sanity.swg` and `013_004_borrowing.swg` of the reference each
  describe a mechanism. None says whether a use after free, a read out of bounds or a race is possible in a program
  that uses no unchecked operation, nor in which configuration.
- Next: list the classes of faults of `tests/safety/corpus/README.md`, with what excludes each one and where.
  Publish the page once std.compiler.046 has settled the marker.
- Done when: one page of the reference states it for each class, and a test of `tests` backs each statement.
- Related: std.compiler.046, std.compiler.050

### std.compiler.048 — Let a module declare the unchecked operations that it uses

- Evidence: a program that imports a module does not learn whether it makes addresses, calls foreign code or touches
  the disk. A `#run` that calls `File.writeAllText` writes its file during `swc run`, before the program starts.
- Next: after the list of std.compiler.046, count which modules of `std` need each kind of operation. If most need
  none, choose the field of `module.swg` and the diagnostic.
- Done when: a module that uses an undeclared operation does not compile, an importer can refuse one, and the code that
  runs at compile time follows the same rule.
- Related: std.compiler.044, std.compiler.046, std.compiler.058

### std.compiler.049 — Give the largest stack that a program can use

- Evidence: a stack that is exhausted is only seen while the program runs. The compiler knows the frame of each function
  and the direct calls. Only a recursion, an indirect call and a function that foreign code calls have no bound.
- Next: add the frames along the direct calls of each entry point, and list the functions that remove the bound.
- Done when: a program without them gets a size in bytes, and the others get the list of what prevents it.
- Related: language.design.071

### std.compiler.050 — Prove a guard once in place of at each turn

- Evidence: read in the code of `release-safe`. The four loops have no guard in the form that normally runs: `for i in n` that
  reads `a[i]`, the loop on an `Array`, the one over `a.count`, and the one that reads `a[i]` and `b[i]` after
  `if a.count != b.count { return 0 }`. The first two are copied without their guards by `loopguardmover.swg`, and the loop that
  was written runs, with its guards, when one of them would fail.
- Evidence: `swc build --module std/modules/core -bc release-safe --show-checks --export-api-dir <dir>` counts what stays in
  `core`: 12910 tests, 5959 of them in loops, for 17787 and 9270 before. 7172 look for an overflow (10275 before), 1191 for an
  index (2681), 1913 for null (1894), and 428 are checks that `core` writes itself (523). The loops that were copied still count.
- Evidence: time added to `release` by the guards of indices and integers only, before and after, on a shared machine with about
  10% of noise. On the 18 measures of the codecs, the video and `sema`, the median goes from 16 to 14% and the worst from
  48 to 35%: `h264` 25 and 35%, `h265` 25 and 28%, `mpeg2` 45 and 19%, `vp9` 48 and 11%, `sema` on `core` 10 and 15%. This is still
  far over the limit of 3%.
- Evidence: the kernels `matmul`, `saxpy`, `cmul` and `particles`, which took 5 to 33 times their time, are within the noise of
  `release`. `spectral` (+142%), `collatz` (+141%), `fib` (+121%), `trialdiv` (+103%) and `imix` (+583%) keep theirs, mostly
  sums and products that can overflow.
- Evidence: 12 of the 13 kernels that end in `release-safe` take 2 to 74 times their time. Without the guard of borrowed values
  (`Swag.SafetyWhat.ValueBorrow`) alone, they take about the times above, so most of the rest is this guard.
- Evidence: what stays compares mostly values read from memory, or sums without a known bound. `i < n / 4` then `a[i * 4 + 3]`
  is not proven either.
- Next: measure again after the changes of `indexsimplifier.swg` that fold the tests decided by the bounds of a counter, and take out
  of `guardprover.swg` what they do too. Then read which guards stay in the loops of `h264`, `h265` and `zstd`, and try the overflow
  flag of the processor for the sums.
- Done when: these four loops have no guard inside, the errors keep their place, a report counts what stays in
  `core` for each kind of guard, and the last measures are here.
- Related: std.compiler.074, language.design.067

### std.compiler.053 — Offer an edit for a mistyped name

- Evidence: `unknown name 'compte'` and `struct 'Item' has no member 'valeu'` come with `help: use 'compute' instead`,
  but without an `edit` record, so `swc fix` cannot apply them. Only corrections of the parser write one, such as
  `and` for `&&`.
- Next: write the edit when only one name is near enough, in a source that the user wrote. Then look at the missing
  closing token, when its place is certain.
- Done when: `swc fix` repairs both programs, and two names at the same distance give no edit.
- Related: std.compiler.057

### std.compiler.054 — Answer a question about the meaning of a source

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

- Evidence: the module accepts sources from memory, but the commands only read files. A tool has to write a change
  in the checkout to know whether it compiles.
- Next: accept a list of files to add, replace or remove, with the digest of what each one replaces, for `sema` and for
  the queries of std.compiler.054.
- Done when: a change is checked with the real module and its imports without a write, with the messages that the same
  files on disk give, and a digest that does not match is refused.
- Related: std.compiler.054, std.compiler.056

### std.compiler.056 — Report the calls whose meaning changed

- Evidence: a new import, a new overload or another default value can change what a call does in a source that still
  compiles. A difference of texts does not show these calls.
- Next: compare two states of a module: the function that each call selects, its conversions and its defaults. Find
  the same call again when only its line changed.
- Done when: tests with a new import, another parameter type and another default list exactly the calls concerned, and
  a new layout lists none.
- Related: std.compiler.054, std.compiler.055, language.design.050

### std.compiler.057 — Propose cleanups that keep the meaning of a program

- Evidence: a search on the text finds functions that only return an expression, variables used once and long
  qualifiers. It cannot tell which ones hold an owner, choose an overload or set the order of the effects.
- Next: start with a missing import that only one module can satisfy, the qualifier of a name, and the names of
  arguments. Check each proposal by compiling the result, and show it as `edit` records.
- Done when: each proposal keeps the overloads, the order of evaluation and the end of the owners, a second run proposes
  nothing, and tests refuse the changes that would alter them.
- Related: std.compiler.053, std.compiler.054, std.compiler.055, language.design.058

### std.compiler.058 — Say what a command runs and what it changes

- Evidence: `--dry-run` shows the inputs and the stages, but not which `#run` would start, which directories would be
  written, or that a cache would be. The help of a command does not say that it executes code of the project.
- Next: list for each command what it reads, writes and starts. Put it in `swc help <command>`, and let `--dry-run`
  name the setups and the directories. State which commands never run code of the project.
- Done when: a caller learns all of this without running code of the project.
- Related: std.compiler.048, std.compiler.059, platform.portability.009, platform.portability.080

### std.compiler.059 — Separate what a program prints from the records of the compiler

- Evidence: a test that prints `hello` without an end of line before it fails gives
  `hellot002.swg:3:53-59: error[sema_err_assert_failed]`. The text of the program and the records share the same output, so
  a program can also print a line that reads as a record.
- Next: give the text of the program its own channel, in the JIT and as a file, and at least start each record on a new
  line. Show the text of a failed test with its test, and the version of the format in `swc info`.
- Done when: a tool reads the records alone, whatever the program prints, also when it stops early.
- Related: std.compiler.054, std.compiler.058, std.compiler.061

### std.compiler.060 — Explain why a module is in a program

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

- Evidence: `Swag.check(f(10) == 10)` reports `check does not hold: f(10) == 10`, and not that `f(10)` was 11.
- Next: keep both operands of a comparison in a check, each evaluated once, and print them within a limit. Start with
  numbers and strings, then the first element that differs in a sequence.
- Done when: the message has both values in the JIT and as a file, and a test counts the evaluations of the operands.
- Related: std.compiler.061

### std.compiler.063 — Run the tests in another order, and several times

- Evidence: the tests run in the order of the sources. Nothing changes this order or repeats them, so a test that only
  passes after another one is not seen.
- Next: add an option for a random order with its seed, and one for a number of runs. Print the seed.
- Done when: a failure that depends on the order comes back with its seed, in the JIT and as a file.
- Related: std.compiler.061

### std.compiler.064 — Check the format without writing

- Evidence: `swc format --dry-run` counts the files that it would rewrite, exits with 0 and names none.
- Next: add a mode that names each file that differs, also when only its line endings do, and exits with an error.
- Done when: the check changes no byte, fails when a file differs, and can show the difference.
- Related: std.compiler.065, std.compiler.066

### std.compiler.065 — Format what an editor holds

- Evidence: `swc format` reads paths and writes the files back. An editor cannot format a text that is not saved, nor
  a selection, and a source that does not parse is left as it is.
- Next: read a text from the standard input and write the result, with a file name that finds its `.swc-format`. Then
  accept a range of lines, and state how far it extends. Then format the parts of an incomplete source that parse.
- Done when: an unsaved text, a selection and an incomplete source are formatted without a file, and the rest of the
  text keeps its bytes.
- Related: std.compiler.064

### std.compiler.066 — Leave directories out of a format run

- Evidence: a run on a directory or a module skips only the hidden directories. A generated or foreign source that is
  visible is formatted with the others.
- Next: choose where the excluded paths are written, `.swc-format` or a file of their own, and how nested rules combine.
- Done when: the check and the rewrite leave out the same files, and a file named with `--file` is still formatted.
- Related: std.compiler.064

### std.compiler.067 — Write the public API of a module as data

- Evidence: `makeModel` gives the public API of a module to a program that uses the library. The `doc` command only
  writes pages, so another tool has to read HTML. Nothing lists the public declarations without documentation, and
  nothing compares the API of two versions.
- Next: write the model beside the pages, with an identity for each declaration that does not depend on its place. Then
  use it for two reports: what has no documentation, and what was added, removed or changed since another model.
- Done when: a test reads the file back, the identities are the same after an unrelated edit, and both reports have a
  test for each case.
- Related: std.compiler.069, std.compiler.071

### std.compiler.068 — Search all the modules from any page

- Evidence: a page holds the index of its own declarations, so a search in `std.core.html` never finds `Gui.Wnd`.
  [design-swag-identity](../.agents/skills/design-swag-identity/SKILL.md) wants each page to be one file that needs no
  other.
- Next: choose between a page `search.html` with the index of the whole workspace, and links to the other modules when
  a search finds nothing.
- Done when: a search typed on any page leads to a declaration of another module, and the other pages stay single files.

### std.compiler.069 — Give the documentation and the examples without a network

- Evidence: `swc help <command>` lists options, without an example or a default. `swc new` makes a script or a module
  and nothing else. The reference, the pages and `examples` are only found in a checkout or on the site, whose
  version can differ from the compiler.
- Next: use the data of std.compiler.067 for `swc docs show` and `swc docs search`. Describe each example: what it
  teaches, what it needs, what it writes or opens, and how to check it. Then list, show, copy and run them.
- Done when: without a network, a newcomer finds a language rule, a function of `core` and an example of the same
  version as the compiler, and gets from an empty directory to a program with a test.
- Related: std.compiler.054, std.compiler.067, std.compiler.070, language.design.049

### std.compiler.070 — Compile the examples of the documentation comments

- Evidence: `swc doc` colors a block of Swag code and compiles none. A comment with `let a = zork(1)` gives a page and no
  message.
- Next: make a test of each block, with a mark for the ones that are not complete and one for an expected error. [Rust
  does so](https://doc.rust-lang.org/rustdoc/write-documentation/documentation-tests.html).
- Done when: every block of `std` without a mark compiles, and a broken one is reported at its place in the comment.
- Related: std.compiler.069

### std.compiler.071 — Report a documentation reference that leads nowhere

- Evidence: a comment with `[[nowhere]]` and `[text](#zork)` gives a page that shows the first one as plain text and
  links to an anchor that does not exist. `swc doc` says `doc ok`.
- Next: report a reference that has no target, several, or one that is not public, at its place in the comment or the
  page. Leave links to other sites alone.
- Done when: `swc doc --no-output-doc` fails on both, and accepts a reference to another module.
- Related: std.compiler.067, std.compiler.068

### std.compiler.072 — Reuse the work of what did not change between two builds

- Evidence: `swc build` keeps the files of a module when none of its inputs changed. It also keeps what it knows of
  the imports of one module, see `HeldImports`. Before that, with four threads, on 2026-12-24, in seconds:

  | | `swagcapture` release | devmode | `swagscope` release | devmode |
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
  place of 5.2 in release, 2.8 in place of 4.9 in devmode, with the same file, and its tests pass.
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
- Evidence: two facts keep the summaries of the imports from being used as they are. A function reached only through a
  constant is unknown when its group comes later in the order, and `VariableUses` looks at which functions of the whole
  program write a variable. What depends on them has to be judged again.
- Not verified: that the kept imports are found again after a restart of Windows. When they are not, each build only
  starts from nothing.
- Next, in this order, each step being useful alone:
  3. Keep the summaries of the views with the imports.
  4. Keep the machine code of each function too. `mergeTails`, `mergeFunctions`, `splitEntries` and `shareSlots` come between
     it and the optimized code, and what a function saves depends on the registers of those that it calls.
  5. Keep the module itself in the memory of `HeldImports`. When only bodies changed, check these again, with what ran
     them, copied them or inferred a type from them. Any other change goes back to the imports alone. Each source then needs
     room of its own for its positions.
- Decision to take: whether step 5 can give a file with the same code in other places than a build from nothing.
- Done when: an edit in one body writes again only the functions that depend on it, the result is identical to a build
  from nothing, and a new option, compiler or target reuses nothing wrong. A test makes edits at random, and compares each
  build with one from nothing.
- Related: std.compiler.013, std.compiler.030, std.compiler.096

### std.compiler.073 — Set a memory budget for the compiler

- Evidence: on Linux with four threads, the peak of a build of `swagscope` is 890 MB in release and 957 MB in devmode.
  It is at the analysis of the views, a little above the evaluations that end the bodies. The instructions then take
  200 MB, the trees 100, the tokens 59, the symbols 57, the texts 47 and the marks 35. The writer of the file stays
  under 810 MB, now that the allocator gives back what it keeps before the optimizer and before that writer.
- Evidence: each thread of the analysis of the views adds about 15 MB: 60 MB with one thread and 100 with four.
- Evidence: about forty places read the trees by their source, and some of them resolve a symbol of the runtime after the
  bodies. A task can still write the trees of a module for the next command.
- Next: list what reads the trees once the bodies are written, with a compiler in devmode that finds them empty, then
  free those of the imported modules there. Let a command compare a build with its limit.
- Done when: the builds of `core`, `gui` and `swagscope` have a limit that a command checks, and stay under it.
- Related: std.compiler.072

### std.compiler.074 — Read the buffer of a collection once before a loop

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

- Evidence: `var w: W1`, then `drive(w, n)` with `func drive(w: IW, n: u64)`. Once `drive` is copied in its caller, the loop
  still loads the address of the method from a constant table at each turn, and calls it there.
- Next: read a function address in the constants of the module as the direct function, so that it can be copied too.
  `IndirectResolver` does it for the closures. Then look at the allocator and the writer of a context that nothing
  changes in a region.
- Done when: this loop has no call, and an interface that the program can replace still calls its method.
- Related: std.compiler.074, std.compiler.076

### std.compiler.076 — Make a copy of a function for the constants of a call

- Evidence: a hash called as `mur(p + i, 13)` runs its general code, with both loops, when it is not copied in the caller.
  Only two cases are handled: a parameter that is the same constant in every call, and a call with constants only.
- Next: when a constant decides a test, a number of turns or a table in the called function, optimize a private copy
  for it, and keep the copy only when it is clearly shorter. Share the limit on the size with the inliner.
- Done when: the call above runs a copy that never tests the length, the code of `core` grows by less than 1 %, and
  a constant that is only data makes no copy.
- Related: std.compiler.012, std.compiler.075

### std.compiler.077 — Write once the cleanup that the failures of a function share

- Evidence: a function with six `let x = try make()` of a `String` holds 21 drops: each failure writes the ones of all
  the variables before it. The number grows as the square of the calls.
- Next: let a failure drop its last variable, then go on with the code of the failure before it. A stop inside a drop must
  still show the right place, and the variables keep their order.
- Done when: the number of drops written in this function grows as the number of calls, with the counts and the order of
  `tests/native` unchanged. Give the size of the applications before and after.
- Related: std.compiler.078

### std.compiler.078 — Share the rare path of a function that is copied

- Evidence: a loop of `a.add(x)` on an `Array!{s32}` takes 186 instructions, as the whole path that allocates and moves the
  elements is copied with the short one, and it reads the fields of the array in memory. A larger function, such as
  `ConcatBuffer.addBytes`, is not copied at all, so its short path always costs a call.
- Next: copy only the short path of a function, and call the rest, chosen by what leads to a trap, a failure or an
  allocation. The source can also state it.
- Done when: the loop above calls one shared function to grow, `core` and the applications are smaller, and the
  programs of `bench/codegen-benchmark` are not slower.
- Related: std.compiler.077, std.compiler.084

### std.compiler.079 — Keep small structures out of memory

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

### std.compiler.080 — Vectorize the sums of wider products

- Evidence: `s += d * d`, where `s` is a `u64` and `d` a `u32` extended to 64 bits, runs one element at a time. So does
  the sum in a `u64` of products of `u16`. The sums of `u32` and of `value % 1000` in a `u64`, and the least of a list of
  `s64`, use vectors of 32 bytes.
- Next: multiply the even and the odd lanes to 64 bits, as the remainder already does.
- Done when: the loops of `tests/native/optimizer/widened_sums.swg` use vectors, with the same sums for every
  length, and short lists are not slower.
- Related: std.compiler.012

### std.compiler.081 — Divide the lanes of a vector together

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

- Evidence: a loop that calls a small function without calls of its own still keeps its address, its counter and its
  total in the registers that every function must save, and saves four of them. The called function changes two.
- Next: record the registers that a function without calls destroys, once its code is written, and use it in the
  callers. The threads write the machine code in parts, so choose an order that does not depend on them. Leave out the
  functions whose address is taken.
- Done when: this loop saves no register, `bench/codegen-benchmark` is not slower, and the result does not depend on the
  number of threads.
- Related: std.compiler.012, std.compiler.013

### std.compiler.084 — Guide the optimizer with a run of the program

- Evidence: nothing records how often a call or a branch runs. The inliner, the choice between a branch and a selection,
  and the order of the functions in a file only use the shape of the code. A selection wins when a branch goes either way at
  random, and loses when it always goes the same way, which the code does not tell.
- Next: measure first what a profile could give: write by hand the frequencies of two programs of `bench/`. If the gain is
  worth it, count the calls and the branches in an option of `build`, and match them to the functions by their content.
- Done when: programs that were not used for the profile are faster too, an old profile is ignored without an error, and a
  build without one gives the same file as before.
- Related: std.compiler.078

### std.compiler.085 — Let a module keep its rounding of floats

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

- Evidence: on 2026-12-24, in WSL, `swc examples/scripts/flappy.swgs` stays open after SIGTERM, with `timeout 8`, and only
  SIGKILL ends it. `/proc/<pid>/status` shows that a handler catches the signal, although `backend/faults.linux.swg`
  installs none for it.
- Next: find which library installs the handler, with `strace -e rt_sigaction`, and whether the built program does the same.
- Done when: SIGTERM ends a script and a native program with a window.

### std.compiler.089 — Replace release 0.1.1200, whose release code can be wrong

- Evidence: in a loop of one block, `f(i + 1)` can receive `i` in release code. It comes from 3517b923, which is in the
  commit of the published release 0.1.1200, `216c14bda4`. The base compiler of `swc-base.json` is this release.
- Next: once the correction of the x64 back end is on `master`, the session that publishes decides with the owner on a new
  release and a new base. Until then, compare a strange release result with devmode.
- Done when: the latest published release and the base compiler hold the correction. That release also finds its
  standard library when `PATH` starts it: then remove the note about `SWAG_PATH` from `README.md` and
  `getting-started.md`.

### std.compiler.091 — Bring the checks of the CPU shaders to the speed they had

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

- Put off by the owner: a program is compiled from the sources of its modules, and std.compiler.072 looks for the same
  speed. Do not start it before the owner asks for it.
- Evidence: with `--import-api-dir` for every module but `gui`, the semantic pass of `swagcapture` took 1.2 s instead of
  4.8, then stopped on the errors below.
- Evidence: every module of `std` exports its interface, for Linux and for Windows. Then `swc sema` of a program that
  imports one passes, except for `pixel`, `video`, `screen`, `gui` and `prism`: a `#run` cannot call a function whose
  code is only in a library. All of them stop on `Core.Latin1.compare` in `svg/parse.swg:1185` of `pixel`. Checked whole,
  their interfaces also stop in `image/decode/decode.swg:299` of `pixel`, `decode/reader.swg:26`, `encode/writer.swg:27`
  and `encode/heif/jpeg.swg:117` of `video`, `controls/pdf/encode.swg:253` of `gui`, and
  `device/vulkan/api/shader/glsl/builtintable.swg:100` of `prism`.
- Next: let a `#run` load the library of the host. First say what happens when the target is another system, whose
  library cannot be loaded, and what the variables, the context and the `#init` of a loaded library are. Then compile the
  three applications on the interfaces.
- Done when: the three applications compile on the interfaces of the standard modules and pass their smoke tests.
- Related: std.compiler.009, std.compiler.072

### std.compiler.097 — Say that a native program used too much stack

- Evidence: on 2026-12-24, on Linux in devmode and in release, a built program whose calls never end stops with SIGSEGV,
  status 139, and prints nothing. The main thread, a thread of `Core.Threading` and one frame of 16 MB
  do the same. `swc test -e native` reports that the executable exited with code 139: only the last `event=start` line tells
  which test it was. `swc run` on the JIT says `the program uses too much stack`, since its code compares `rsp` with a
  limit. Windows was not run.
- Evidence: a null pointer that a native program follows is also a bare SIGSEGV outside of tests. In tests the handler of
  `runtime/os.linux.exception.swg` reports it, on an alternate stack that only the thread of the tests has.
- Choice: a handler on an alternate stack costs nothing in the generated code, and also covers the null pointer. Each
  thread needs its own stack of 64 KB, made in the start of the threads of the runtime and of core. In C, making and
  ending a thread took 7.5 us without this stack and 10 us with it, the best of 3 runs on a loaded machine. The threads
  of other languages stay without a message, and the handler must leave those of a C library alone.
- Choice: the check of the JIT, `Emitter.checkStack`, needs no signal and works on both systems. It adds a load, a
  comparison and a branch to each function that makes calls or has a frame of 4096 bytes, and a limit for each thread in
  its context. Its cost in time and size was not measured. Code in C that goes too deep still gives SIGSEGV.
- Next: choose with the owner. The handler is enough for a message; the check is only needed to go on after the fault.
- Done when: a native program that uses too much stack prints one error line, on the main thread and on another one, or
  the reference says that the system ends it. `swc test -e native` gives the test in its error in the first case.

### std.compiler.098 — Run a checked compiler before each release

- Evidence: a compiler built with `-bc devmode` checks each index, and stops where the release one reads other memory.
  It found two faults of the compiler, in `leaveFailed` and `withoutModule`.
- Evidence: the crashes of 04:50 and 04:54 are unexplained: nothing shows that one of these two faults caused them.
- Evidence: `sema -bc devmode -j 2` with the checked compiler took 1 min 48 s for std, 2 min 6 s for apps and 2 min 35 s
  for examples on Linux, and 2 min, 2 min 27 s and 2 min 24 s with `--os windows`, on a loaded machine.
- Next: build the compiler with `-bc devmode`, then run `sema` and `build` with it over `std`, `apps` and `examples`,
  with `--os linux` and `--os windows`, in both configurations, and the suite `tests/errors`. Add this step to what
  publishes a release.
- Done when: the publication refuses a release for which this run did not pass.

### std.compiler.099 — Run on Windows the start of an object that a C program holds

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
  `-bc devmode`, and with `/MD`. Then run the test file `pe.linker.swg` of the module `compiler`, which starts such
  programs on Windows.
- Done when: the four runs with `/MT` give both lines, and the reference says what `/MD` does with `#drop`.

### std.compiler.100 — Start a module once when a program and its library both hold it

- Evidence: `consumer` imports `provider` through its interface, and both import `base` from its sources. The `#init` and
  the `#drop` functions of `base` run twice, once in each file, on the same variables. The variables themselves end once,
  in the file that owns them.
- Next: let the program tell its libraries which modules it starts, as `Swag.__linkVariables` does for the variables. A
  library then starts and ends only the modules that no file before it holds.
- Done when: a test in `driver.ends.linux.swg` counts one `#init` and one `#drop` of the third module, for a shared and a
  static library.

### std.compiler.101 — Remove what a stopped build leaves beside the kept imports

- Evidence: `HeldMemory.save` writes `<name>.held.<process>` and renames it. A build of `swagscope` killed during the
  write left this file of 824 MB. `HeldImports.limit` only counts and removes the `.held` files, so it stays until
  `swc clean --cache`.
- Next: remove in `limit` the temporary files whose process is gone.
- Done when: a test leaves such a file, and the next build that writes a memory removes it.

### std.compiler.102 — Accept the sort of values that hold an array of owners

- Evidence: `Array!{Item}.sort(...)` where `Item` has a field `[3] String` is refused with `sanity_err_borrow_escape` in
  `slice/sort.swg:53`, `buffer[j] = #relocate buffer[j - 1]`: the analysis says that `value`, a local just above, escapes. The
  same `Item` with one `String` instead of the array is accepted and sorts well. `StrictFinding` sorts numbers instead.
- Next: see what the marks of `#relocate` say of the elements of an array field, which seem to be missing.
- Done when: a case of `tests/sema` sorts such values, and nothing of `tests/sanity` is lost.

### std.compiler.103 — `mtd g(me)` crashes the compiler

- Evidence: `impl S { mtd g(me) {} }` ends `swc test` with a segmentation fault. `mtd g(const me)`,
  `mtd const g(me)` and `mtd g(me, x: s32)` do too. A devmode build reports `index out of range` in
  `collections/array.swg`.
- Next: report that `mtd` already declares `me`.
- Done when: a source of `tests/errors` holds the four forms.

### std.compiler.104 — A block comment removes the blank or line break before the next token

- Evidence: `f /* c */(1)` is a call while `f (1)` is refused, and a line `/* pick */[1]` under
  `var x = arr` makes `x` the element `arr[1]`. The lexer clears `BlankBefore` after a comment
  ([lexer.swg](../std/modules/compiler/src/syntax/lexer.swg)), and `(`, `[` and `{` only test that flag.
- Next: count a comment as a blank, and keep a line break that comes before it.
- Done when: a test of `tests/lexer` holds the two cases.

### std.compiler.105 — Name the fix for the habits of other languages

- Evidence: `expected ';' to separate statements` is all that is said for `f (1)`, `S !{s32}`, `S<s32>`,
  `x := 3`, `a as s32`, `func f(x: s32): s32` and `func f() s32`. Others cascade or name an unrelated
  token: `i++`, `for i in 0..10`, `a[1:2]`, `orelse return`, `case 1 {`, `var a, b = 1, 2`, `elif`, `#if`,
  `func f(const x: s32)`, `E::A`, and `/*` inside a comment, such as in `path/*.swg`, which only reports an
  unclosed comment.
- Next: give each one its message and its edit, and consume the foreign token so that nothing follows.
  Start with `->`, the blank before a postfix, and `to` or `until`.
- Done when: each form has one report in `tests/errors/parser` that shows what to write.
- Related: std.compiler.003.

### std.compiler.106 — `catch ... as` reads across a line break

- Evidence: `catch g() as e` followed by a line `.n += 1` reports that `as` cannot name an existing place.
  `parseCatchBinding` looks for a `.` after the name without testing the line
  ([parser.swg](../std/modules/compiler/src/syntax/parser.swg)).
- Next: stop the name at the end of its line.
- Done when: a test of `tests/parser` holds the two lines.

### std.compiler.107 — Stop a Windows test on a fault of the processor

- Evidence: a test program that `swc` builds for Windows ends with `0xC0000005` on a read of address 16, inside
  `Swag.catchPanic` or not: no handler runs. `native/runtime/allocator_stale_access.swg`, in `devmode`, ends the
  whole `native` suite this way. On Linux `Fault.handle` of `runtimesource.swg` sends the thread to the routine that
  stops the program, which `catchPanic` catches.
- Next: register a vectored exception handler at the start of a test program, which does with the registers of the
  Windows `CONTEXT` what `Fault.handle` does with those of the Linux signal.
- Done when: `python tools/tool.py unittests native -bc devmode` passes on Windows.
- Related: std.compiler.017, std.compiler.036

### std.compiler.108 — See that a function of another module always fails

- Evidence: `python tools/tool.py unittests workspace` fails on
  `verify_expectations/tests/cases/functional/lifecycle_summary.swg:125`: `unittest_err_not_raised`. The helper
  `depUafAlwaysFailForReset` is in `api_static_provider`. The same functions in one module are reported; a callee that
  fails on some paths only is not, which is what a caller of the other module seems to see.
- Next: compare what the summary of the callee says about its success path inside its module and in an importer.
- Done when: the workspace suite passes.

### std.compiler.109 — Refuse every time a constant made from the digits of an address

- Evidence: the test of `semantic.partial.swg` near line 109 failed once under load and passed thirty times alone. The
  refusal of `cast #wrap (u16, Alone >> 6)` was missing: the two evaluations can place the data at addresses that give
  the same bits 6 to 21, and the constant is then accepted.
- Next: place the data of the second evaluation at a chosen distance from that of the first in its low bits.
- Done when: the two evaluations cannot give the same digits, and the test passes in a thousand runs.

### std.compiler.110 — End the two panics of the compiler tests in devmode

- Evidence: on Windows, on 2026-12-24, `python tools/tool.py batches -bc devmode` fails on `driver.levels.swg:85` and
  `strictwatch.swg:296`, both with `panic: lower bound out of range` in `core/src/collections/array.swg`. Release does
  not check this bound, and passes.
- Next: find the two callers, which belong to the levels and to the watcher of the strict programs.
- Done when: the two tests pass in devmode.
