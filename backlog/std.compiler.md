# Compiler Module Backlog

This file owns `swc`, the Swag compiler: the module `bin/std/modules/compiler` and the program
`tools/compiler/swc`. Its design and its contracts are in
[docs/design/compiler/README.md](../docs/design/compiler/README.md). Only std.compiler.020 and 042 concern
`swc-cpp`, the C++ compiler it replaces, until `src/` is deleted. Where an evidence names `swc-cpp`, it is a result
that `swc` has to reach, not work on `swc-cpp`.

### std.compiler.003 — Report where a syntax error came from

- Evidence: `parser_err_expected_token` and its family can say what was being parsed, in their `{because}` part.
  This module never fills it. The 91 sources of `bin/unittests/errors/{lexer,parser}` pass without it.
- Next: find the places of the parser where that fact helps, such as an argument list or a generic argument
  opened many lines above, and give it there.
- Done when: a source of `bin/unittests/errors/parser` checks the fact for each of these places.

### std.compiler.004 — Pass the whole language suite

- Evidence: `swc suite -d bin/unittests/<suite> -bc release` is the measure. The 367 sources of `errors/sema` pass.
  Left: 3 rejected of `jit`, 4 rejected of `sema`, 5 of `safety`, 7 of `native`, 2 wrong of `errors/native`
  (`sema_err_constant_storage_not_static` never comes) and 15 of `sanity`.
- Evidence: the suite compares the identifier and the line of a message only. A throwaway script compared the rest with
  the errors of `swc-cpp` on `errors/sema`. Of 1220 errors, 47 have another text, 41 have other notes, 4 have other helps
  and 93 start at another place of the line. About half of them are choices, which the design document lists.
- Next: report `sema_err_constant_storage_not_static`. Then say what is still missing: the chain of a cyclic dependency
  with its notes, the note of an attribute that the runtime declares, what a function that is not constant reads,
  the `const` of a value that a cast would lose, the names of the parameters in the type of a function, the type of
  a `#code` parameter, and the `typeinfo` of a compared type.
- Done when: the tool reports every source as passed, except those that the design document lists.
- Related: std.compiler.022, std.compiler.028, std.compiler.036

### std.compiler.009 — Pass every module of the test workspace, and hold all native libraries

- Evidence: 35 of the 39 modules of `bin/unittests/workspace` tried in release on Linux pass their tests.
  `borrow_field_consumer`, `owns_field_consumer` and `verify_expectations` expect messages of std.compiler.022.
  In `artifact_shared_jit_consumer`, a `#run` calls a module linked as a shared library, and the assertion on
  the shared context does not hold. `runtime_context_dynamic_consumer` is in std.compiler.026.
- Evidence: a program for Windows holds COFF objects and archives of clang, and uses import libraries. Nothing has tried
  the static library of C of MSVC (`libcmt`, `libucrt`) yet, nor objects of `cl.exe`. An object that has thread-safe
  local statics or type information needs that library, and a machine without it gets the name of the missing symbol.
- Next: decide what a `#run` shares with a module linked as a shared library. Try the objects of `cl.exe` on Windows.
- Done when: `bin/unittests/workspace` passes on both systems, and a program holds an archive made by `cl.exe`.
- Related: std.compiler.022, std.compiler.026, platform.portability.003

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

- Evidence: with `-bc release`, on a shared machine with interleaved runs, 13 small programs written like real ones
  (codecs, hashes, parsers, containers, images, matrices) take 0.98 times the time of clang 18 `-O2` and 0.68 times that
  of `swc-cpp`, as a geometric mean. The largest gaps with clang are a JSON reader (59.7 against 32.5 ms), a product of
  a matrix and a vector (38.3 against 24.4) and a UTF-8 decoder (45.4 against 33.4). ChaCha20 (261 against 226) and an
  image resize (236 against 204) are behind too. The JSON reader is also behind `swc-cpp` (52.5).
- Evidence: a matrix applied to the elements of an array stays scalar, since the matrix and the array can be the same
  memory; clang tests it once before the loop. The short sides of a loop, as in a decoder, all jump to the same end,
  where clang repeats it.
- Evidence: the copies of variables that go to a function by address stay, since nothing tells whether the function
  keeps the address. In swagvault, about 800 copies stayed for this reason.
- Evidence: short loops over a few elements and a `switch` over a short sequence that repeats, which jumps through a
  table, could be 1.5 times slower than a chain of comparisons. They were not measured again.
- Evidence: the video decoders of `bench/video-benchmark` and the automaton of `Parser.RegExp` were not measured with
  this compiler.
- Next: take the largest gap first, and add the transformation that closes it. Measure with the runs of the compilers
  interleaved: one measure on a loaded machine is wrong by up to 40%.
- Done when: each program of `bench/codegen-benchmark` runs within 10% of the time of the best C compiler, or an entry
  of this file explains the gap.

### std.compiler.013 — Compile the sources of a module in parallel

- Evidence: the driver reads, lexes and parses the sources of a module on `Core` jobs, with the same
  output for any number of workers. Its scaling was only measured on a loaded machine. In the semantic
  pass, threads share the judgments of the values and of the views. The bodies stay on one thread, and take the
  largest part: with four threads in devmode, 3.1 of 4.2 s for `swagcapture` and 6.4 of 10.0 s for `swagscope`.
- Next: measure the scaling of the parsing on a quiet machine, then design the
  semantic tables so that their content does not depend on the order of the jobs.
- Done when: the semantic pass of `bin/std/modules/core` takes less than half the time with eight workers, and builds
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
- Related: std.compiler.004

### std.compiler.017 — Finish the validation of the x64 JIT on Windows

- Evidence: on Windows 11, the tests of the module pass in release and in `devmode`, and the suites of
  `bin/unittests` give the same results as on Linux but for the points below.
- Evidence: the code of the JIT has no unwind table there (`RtlAddFunctionTable`), so no debugger or handler of the
  system can cross it.
- Evidence: `native/runtime/allocator.swg:672` does not hold on Windows, where the call stack that the allocator
  records is empty. `safety/value_borrow_allocator.swg` fails on both systems: the expected `safety_err_runtime` does
  not come.
- Evidence: a source that its `#global if` leaves out counts as passed, so the two systems cannot be compared by
  their totals.
- Next: find why a program for Windows records an empty call stack, then correct `value_borrow_allocator.swg`. Then
  let the suite count apart a source that its `#global if` leaves out.
- Done when: the same sources pass on both systems, and a debugger shows the callers of a function of the JIT.
- Related: std.compiler.028

### std.compiler.020 — Retire the C++ sources

- Evidence: decisions of the owner. The compiler written in Swag is `swc`, the name that the C++ one had, which is now `swc-cpp`. It fuses the
  multiplications in `release`, and records every golden image. `src/` stays as a fallback until the known
  differences are settled, then goes away. No compiler is stored in the repository: a published release holds the
  base that builds the current sources, `tools/compiler/swc-base.json` pins it, and it is replaced only when
  the sources need a newer one.
- Evidence: everything that serves only the C++ compiler is under `src/`: its project, its build tools, its backlog
  and its coding rules. Outside it, `tools/tool.py`, `tools/linux.py`, `tools/linux-tests.py`, `tools/windows_tools.py`,
  `tools/setup.sh` and `tools/README.md` still name it.
- Evidence: `performance.md` and the table of `README.md` give figures measured with the C++ compiler, and link to its
  backlog, as `why-swag.md` does. `why-swag.md` shows `sanity_err_collection_mutated`, which `swc` does not find
  yet (std.compiler.022).
- Evidence: in release, `Wnd.destroyNow` of `gui` loops for ever on a window that waits to be destroyed, where
  devmode asserts.
- Evidence: the pages of `bin/help` were not written again since `swc` became the compiler of the repository.
- Evidence: the owner keeps `src/` for now. Once it is gone, `bin/` may take the name `src/`, because it only holds sources.
  `findRoot` of `driver/moduleset.swg` looks for a directory named `bin`, so a published base has to know the new name
  before the rename, which needs every session to pause.
- Evidence: the JIT now registers the unwind tables of its functions on Windows, for the test at `allocator.swg:672`.
  It was written and tested on Linux only: run the tests of `core` and of the compiler on Windows.
- Next: settle std.compiler.022, 028, 036, 038, 039 and 040, then these texts and tools, and write `bin/help` with
  `python tools/tool.py docs`. Measure the figures of
  `performance.md` again with `swc`.
- Done when: `src/` is removed, no tool, instruction or page names it, and a clean checkout builds `swc` and every
  workspace.
- Related: std.compiler.035, std.compiler.042

### std.compiler.022 — Report the errors that need the values of a program

- Evidence: the 64 sources of `bin/unittests/sanity` pass, and `core`, the other modules of `std`, the
  applications and `swc` give no false error, in `release` and in `devmode`.
- Evidence: `sanity_err_borrow_owning_cast` does not exist here. `borrow_effects.swg`, in the module
  `verify_expectations` of `bin/unittests/workspace`, expects it.
- Evidence: a function that stores the address of its own variable in the memory of its caller, then clears it, is
  accepted, also when a check can fail in between and leave it there.
- Next: write `sanity_err_borrow_owning_cast`, then decide the last case.
- Done when: every source of `bin/unittests/sanity` passes, and `core` gives no false error.
- Related: std.compiler.004, std.compiler.020

### std.compiler.024 — Run long compile-time evaluations as machine code

- Evidence: most of the 1261 evaluations of the semantic pass of `core` run a few instructions, and four run
  millions. The P-256 table alone charges 38 million, after the fusion of instructions. The interpreter
  spends about 3 ns on each, and a third of that finds the next one, so fusing more brings little.
- Evidence: `swagscope` makes 20500 evaluations, and most take less than 1 ms. Two of its `#run` take 1.8 s together,
  sky.builtin.swg and localization.swg, 0.75 s of it to write the functions that they call. The second one runs as
  machine code, for which the 86 MB of data of the program are copied three times.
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
- Related: std.compiler.022

### std.compiler.026 — Share the state of a library that a program loads itself

- Evidence: the consumer `runtime_context_dynamic_consumer` of `bin/unittests/workspace` states that a library shares the
  context of the program that loads it, and it looks for names that `swc-cpp` made:
  `__swc_api_<module name in hexadecimal>__ctx_dynamic_read_context`. swc exports the same function as
  `ctxDynamicReadContext`. With these names in a copy, the comparison of the contexts included, it passes as a file on
  Linux in release and devmode, which is how `tools/tool.py` runs it. With its own names it fails.
- Evidence: on Windows the consumer also looks for `__swc_rt_stage`, which `Core.NativeLibrary` calls when a library has
  it. Without that part, the copy passes under Wine in release.
- Evidence: a program that the compiler runs in memory shares nothing, and the copy fails with `--test-jit`. A program that
  only takes the address of `dlopen` shares nothing either.
- Evidence: a workspace never writes an interface, as its programs take the sources, so `--import-api-module` only finds
  one that `--export-api-dir` put in the output directory of the standard library.
- Evidence: a function that the interface gives without its body cannot run while the program is compiled, as in
  `const Valid = #run Path.isValidPathName("a")`. The message says so.
- Decision for the owner: what a Swag library that a program loads itself shares with it. This consumer is the only
  code of `bin/` found to load a Swag library; the other uses of `NativeLibrary` load those of the system.
  - Option 1, recommended: it shares nothing. The library has its own runtime, context and allocator, and the caller
    passes what it needs as arguments. The commit "Share the context of a program with the libraries that it loads
     itself" is reverted. The consumer uses its exported names, checks
    that the two contexts differ, and loses `verifyExpandedContextSlot`, which tests a hook that only `swc-cpp` writes.
    Memory allocated on one side must be released there, and an error cannot cross the border.
  - Option 2: it takes the context of the program, through a call of its `name#start` with the tables of the program.
    It needs a check that both sides have the same layout of `Swag.Context`, and rules for the allocator of the
    library and for the threads that still run when it closes. The consumer changes its names, and its test of
    the thread slot on Windows. It can come after option 1 without a change to the programs written for it.
    This is what that commit does, on Linux and Windows, with one difference: the program lends the function that finds
    a context, as there is no call to `name#start` when the system starts the library. Nothing checks the layout yet.
    The threads of the library end before it closes. The program has no more code when it loads nothing.
  - Option 3: the names and the hook of `swc-cpp` come back too, so that the consumer passes as it is. It keeps an
    interface that nothing else uses.
- Recommendation: option 1 now, so that the switch does not wait. Option 2 when a program loads plug-ins written in Swag.
- Next: the owner chooses. Then change the names in the consumer, and what the chosen option asks.
- Done when: the consumer `runtime_context_dynamic_consumer` passes with `swc`, or the reference states the other rule.
- Related: std.compiler.009

### std.compiler.027 — Refuse the result of a function of a namespace as a receiver

- Evidence: for `mtd get()` without `const`, `D.make().get()` is refused, because the result of a
  function cannot be changed. `N.D.make().get()`, with the namespace `N` in front, is accepted.
- Next: find the type through the whole path of names when the receiver of a call is checked.
- Done when: both forms give `sema_err_cannot_cast_const` at the call.

### std.compiler.028 — Account for the wrong sources of `bin/unittests/native`

- Evidence: `swc suite -d bin/unittests/native` reports four sources whose assertion does not hold, on Linux and on
  Windows alike.
- Evidence: `operators/fresh_aggregate_ownership.swg:24` counts lifecycle calls that this compiler avoids. The
  difference is intended and described in `docs/design/compiler/README.md`.
- Evidence: `lifecycle_return_storage_local.swg:45` counts the moves of a returned local. This compiler makes one
  move where the test expects none, for locals of separate scopes and for a local that a closure captures by `ref`.
  In one other case it makes none and the test expects one. The values are right.
- Evidence: `runtime/error_storage.swg:342` counts the blocks that hold the errors of a thread after each level of
  handling. It expects each level to give its storage back.
- Evidence: `functions/value_borrow_edges.swg:9` does not hold either, and has no known cause yet.
- Next: give back the storage of an error with the level that handled it. Build the returned local in the storage
  of the caller in the cases above. Then let the suite know an intended
  difference, so that it reports no wrong source.
- Done when: the suite reports no wrong source on both systems, without an assertion removed.
- Related: std.compiler.017, std.compiler.036

### std.compiler.029 — Bring the analysis of the views under a tenth of the semantic pass

- Evidence: the analysis adds 14 % to the instructions of the semantic pass on `core` and `pixel`, and 18 % on
  `gui`. Without the summaries of the calls, it adds 8 to 9 %, but finds 81 of the errors that
  `bin/unittests/sanity` expects in place of 243. It took 57 % on `gui` before the first corrections.
- Evidence: no function is slow by itself on `gui`. The 100 slowest of 20000 take a third of the time, and the
  time goes to the blocks that are visited again, five times in the large functions with loops.
- Evidence: in devmode, the analysis takes 14 % of the time of the semantic pass of `swagcapture` with one thread and
  16 % of the one of `swagscope`, then 10 % of both with four. The functions that call each other stay on one thread.
- Next: skip a function that neither stores nor returns an address. Then visit again only the instructions that
  depend on a fact that changed, in place of the whole block. Generic instances with the same code can share
  one summary.
- Done when: the analysis adds less than 10 % on `core`, `pixel` and `gui`, with the same reports.
- Related: std.compiler.022

### std.compiler.030 — Shorten the first run of a script

- Evidence: on four threads, the first run of a script that imports `core` and prints one line takes 32 ms once
  the syntax of the modules is in the cache. A script that opens a window starts with the functions that others
  used, while the rest is compiled. After a change, `bin/examples/scripts/chess.swgs` runs after 0.45 s and draws
  its window after 0.8 s; 0.25 s of this are its own work. The lowering of the first part takes 0.33 s on one
  thread. The very first script of a set of modules still waits for all of them: 2 s for `chess.swgs`.
- Next: make the lowering of the first part cheaper.
- Done when: the window of `chess.swgs` is drawn less than 500 ms after a change.
- Related: std.compiler.022, std.compiler.024

### std.compiler.032 — Say what ends the global variables of a program

- Evidence: `swc` does not run `opDrop` for a global variable. The runtime has `__dropGlobalVariables`, which
  reads `Swag.globalsToDrop()`, but nothing calls it, and the reference only promises the `#drop` functions. `swc`
  ran `opDrop` after every `#drop` until it broke the end of the applications: `Application.opDrop` hid its windows
  after `gui` had closed its connection.
- Next: choose one rule. Either remove `Swag.globalsToDrop()` and state that `#drop` is the only end, or run
  `opDrop` module by module, the importing module first, each one after its own `#drop`.
- Done when: the reference states the rule, and a test has a global variable whose type has `opDrop` in two modules.
- Related: std.compiler.020

### std.compiler.033 — Decide what a loop on a negative count does

- Evidence: the reference says that the count of `for count` must not be negative, but no check says so while the
  program runs. `for i in v.count` with `v.count == -3` runs no iteration, in every configuration.
  A constant count is refused.
- Next: either check it under `Swag.Safety` with a message of its own, or state in the reference that a negative
  count runs no iteration.
- Done when: `bin/reference/modules/language/src/005_002_for.swg` and a test agree.
- Related: std.compiler.020

### std.compiler.034 — Decide the tolerance of the second lossy pass of JPEG 2000

- Evidence: the test of `bin/std/modules/pixel/tests` in `image.exr.j2k.swg:29` accepts a relative distance of
  1e-3 after a second lossy pass. In a release executable, one sample of 1360 is at 1.27e-3. In devmode, where no
  multiplication is fused, the largest distance is 0.954e-3, which nearly reaches the tolerance already.
- Next: compute the distance that the quantization of this pass allows, then set the tolerance from it, or find the
  product whose fusion moves the sample.
- Done when: the native tests of `pixel` pass in release, with a tolerance that has a stated reason.

### std.compiler.035 — Record the last golden images with `swc`

- Evidence: decision of the owner: `release` fuses the multiplications, and every golden reference comes from `swc`.
  210 references were recorded again on Linux: `pixel` 1, `gui` 42, `swagvault` 9,
  `swagcapture` 55, `swagscope` 95 and `prism` 8, one of them a text. Windows passes the first 202. Without the fusion,
  `swc` and `swc-cpp` gave the same pixels on every image compared that way, 5 of `prism` among them. The light image
  `spot` and the text `graph/lod.clusters` of `prism` were not compared without it.
- Evidence: three of the references of `prism` have a second version for Windows (`upscale-30`, `sky-noon` and
  `graph/lod.clusters`), and `swc` on Linux now gives exactly that version.
- Evidence: a chart axis of `swagscope` showed "-0%" with the fusion. The application now computes its ticks with
  `chartTickValue`, and its images did not have to change.
- Evidence: the four video images `menus.video.frame.paper`, `menus.video.options`, `menus.video.subtitles.fr.paper`
  and `viewer.video.shortcuts.ink` do not depend on the fusion.
- Next: pass the goldens of `prism` on Windows, and explain the four video images.
- Done when: every golden pass of the repository is green with `swc` on both systems.
- Related: std.compiler.020

### std.compiler.036 — Accept every program of the language suites

- Evidence: these sources of `bin/unittests` fail. `execution_lane`: a `#run` that changes a
  global variable that the next one reads. `sema/literals/basic` and `sema/types/integer_arithmetic`: constants of more than
  64 bits, since `WideInteger` in `src/semantic/constant.swg` holds a magnitude of 64.
- Evidence: `value_borrow_edges`, `value_borrow_dynamic`, `lifecycle_return_storage_local`, `error_storage`, `bound_check` and, in
  `safety`, `cwe415` and `cwe416` fail too. `fresh_aggregate_ownership` counts a move that
  `docs/design/compiler/README.md` decides to spare.
- Evidence: an executable for Windows whose constants replace more than the two low bytes of an address asks to stay at
  its base address, without `.reloc`. No such program has run on Windows: `union_constant_relocations` is one.
- Next: correct them in this order, without removing or weakening a test. Several sources also cast the address of a
  field of a `const` receiver to a pointer that can write, which is refused here: decide whether the reference states
  that rule, then change the sources or the compiler.
- Done when: the suites of `bin/unittests` pass, or each source left has its reason in the design document.
- Related: std.compiler.004, std.compiler.028

### std.compiler.037 — Store the large constants that are almost all zeros once, or not at all

- Evidence: on Windows 11, in release, `swagscope.exe` has 89.2 MB, against 43.8 MB with `swc-cpp`. The code is
  close, 31.9 MB and 26.1 MB. The constants are not: `.const` has 54.7 MB, against 15.3 MB.
  `swagcapture` has 33.4 MB and 25.0 MB for the same reason, and `swagvault` is smaller with `swc`, 9.3 MB and 15.1 MB.
- Evidence: about 36 MB of these constants, from the third to the 38th megabyte of `.const`, are zeros for 81 to 96 %.
  Runs of zeros of the same length come back many times: at least eleven of 51567 bytes, one every 3.7 MB for most,
  and at least eight of 49391 bytes. The section compresses to 6 MB. The likely cause is the initial value of large
  structures, written whole for each structure that holds another one, but no type was identified.
- Next: name the constants above 64 KB with their type. Then clear the memory and write only the fields that are not
  zero, or share the image of a structure that another one contains.
- Done when: `.const` of `swagscope` is under 16 MB, and the start of the program is not slower.
- Related: std.compiler.020

### std.compiler.038 — Release the storage of a caught error on Windows

- Evidence: on 2026-12-24, on Windows 11 in release, two native tests fail with `swc` because blocks remain after a
  `catch ... into`: `bin/std/modules/win32/tests/cases/functional/errors.swg:29` (line 88) and
  `bin/std/modules/core/tests/cases/functional/thread/event.swg:122` (line 227).
  Run `python tools/tool.py std test win32 -bc release`.
- Evidence: `bin/std/modules/prism/tests/cases/functional/usd.memory.swg:143` failed once with `each run keeps blocks`
  in the whole suite of `prism`, and passes alone.
- Next: count the blocks before and after one `catch failWinError(...) into`, and find which value is not dropped.
- Done when: the three tests pass with `swc`.

### std.compiler.039 — Index the one-element array that ends a Windows structure

- Evidence: `bin/std/modules/core/src/filesystem/watcher.win32.swg:200` stops with `index is outside the collection` in
  a program of `swc`, in release. It takes `ref info.FileName[0]`, where `FileName` is a `[1] WCHAR`. The test
  `explorer.swg:242` of `swagscope` ends there, and hides the tests that follow it.
- Next: reduce it to `ref p.items[0]` on a `*const` structure, then look at the bound that the guard compares.
- Done when: `python tools/tool.py apps test swagscope -bc release --test-file explorer.swg` passes.

### std.compiler.040 — Follow an HTTP redirect on Windows

- Evidence: `bin/std/modules/net/tests/cases/functional/http.swg:167` ends with `uncaught runtime error
  [[Net.NetworkError]]` at line 176 with `swc`, on Windows 11 in release.
- Next: print the code of the error, then compare the call of WinHTTP that fails.
- Done when: `python tools/tool.py std test net -bc release` passes.

### std.compiler.042 — Keep the outputs of the two compilers apart

- Evidence: `swc-cpp` and `swc` write a module in the same `.output` directory. After `swc` built `std`, `swc-cpp` takes the
  library of `win32` for its own and stops with `cannot resolve external symbol '__swc_rt_stage_c26d131b'`, even with
  `--rebuild`. It passes once `bin/std/.output/win32` is removed.
- Next: use one compiler in a checkout until `src/` is removed.
- Done when: `src/` is removed.

### std.compiler.044 — State what a foreign function without a borrow summary does

- Evidence: a call follows the `returns`, `stores`, `into`, `frees` masks and their indirect forms that
  `Swag.BorrowSummary` gives to a function of the C convention. A structure that is passed or returned by value, the
  lists of fields and globals, and the functions that a module exports with the Swag convention are not followed.
- Evidence: a foreign function without a summary is taken as one that keeps nothing. No diagnostic tells that the
  borrow rules stop there.
- Next: choose what a foreign function without a summary does: either it may keep all that it receives, or its call
  needs the marker of std.compiler.046. Count the declarations of `win32` and `linux` that each choice changes.
- Done when: the choice is in the language reference and in the compiler.
- Related: std.compiler.022, std.compiler.046

### std.compiler.045 — Report a view that is read after the block of its variable

- Evidence: with `var v = ""`, then `let s = make()` and `v = s.toString()` in an inner block, a read of `v` after this
  block is accepted when `make` returns a `String`. The bytes were freed. The same view put in an array that outlives
  `s` is accepted too.
- Evidence: a view that is returned, that a temporary value lends, or that is read after a method released its block is
  refused, also when an array holds it or when a plain pointer leads to the block.
- Next: give the end of a variable to the analysis of the changes, as a call of the source is. A value that was moved
  before must stay without error.
- Done when: these two programs are errors in every configuration, and `core`, `pixel` and `gui` get no false error.
- Related: std.compiler.022, std.compiler.029

### std.compiler.046 — Give the unchecked memory operations one visible marker

- Evidence: a cast to a pointer, an index on `[*] T`, a pointer arithmetic, a read of the other member of a union, a
  raw copy and a foreign call can all break memory, and nothing common marks them. The `GAP` comments of
  `bin/unittests/safety/corpus` show programs of this kind that are accepted.
- Next: list these operations in `bin/std`. Sort them in three groups: proven, checked by the code around, or trusted.
  Then choose the marker, and the condition that each operation asks for. [Rust separates the two
  roles](https://doc.rust-lang.org/reference/unsafe-keyword.html): stating a condition, and stating that it holds.
- Done when: an operation that nothing proves needs the marker, and its diagnostic names the missing condition.
- Related: std.compiler.044, std.compiler.047, language.design.055, language.design.067

### std.compiler.047 — State what a program without unchecked operations cannot do

- Evidence: the pages `013_002_safety.swg`, `013_003_sanity.swg` and `013_004_borrowing.swg` of the reference each
  describe a mechanism. None says whether a use after free, a read out of bounds or a race is possible in a program
  that uses no unchecked operation, nor in which configuration.
- Next: list the classes of faults of `bin/unittests/safety/corpus/README.md`, with what excludes each one and where.
  Publish the page once std.compiler.046 has settled the marker.
- Done when: one page of the reference states it for each class, and a test of `bin/unittests` backs each statement.
- Related: std.compiler.022, std.compiler.046, std.compiler.050

### std.compiler.048 — Let a module declare the unchecked operations that it uses

- Evidence: a program that imports a module does not learn whether it makes addresses, calls foreign code or touches
  the disk. A `#run` that calls `File.writeAllText` writes its file during `swc run`, before the program starts.
- Next: after the list of std.compiler.046, count which modules of `bin/std` need each kind of operation. If most need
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

- Evidence: read in the code of `release-safe`. The simplest loop, `for i in a.count` that reads `a[i]` on a slice, compares
  `i` with the count twice at each turn: once for the loop, once for the guard. After `if a.count != b.count { return 0 }`, a
  loop that reads `a[i]` and `b[i]` keeps two guards. A loop `for i in n` keeps its guard at each turn. A loop on an `Array`
  compares its buffer with null at each turn.
- Evidence: nothing counts the guards that stay in a program. The time that the guard of borrowed values
  (`Swag.SafetyWhat.ValueBorrow`) takes was not measured on this compiler.
- Next: remove the guard that repeats the test of its loop. Then move out of the loop a test that does not depend on the
  turn. Then keep, with an index, the collection that it was proven for, until a call that can shrink it, and let two equal
  counts share a proof.
- Done when: these four loops have no guard inside, the errors keep their place, and a report counts what stays in
  `core` for each kind of guard.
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
  and nothing else. The reference, the pages and `bin/examples` are only found in a checkout or on the site, whose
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
- Done when: every block of `bin/std` without a mark compiles, and a broken one is reported at its place in the comment.
- Related: std.compiler.069

### std.compiler.071 — Report a documentation reference that leads nowhere

- Evidence: a comment with `[[nowhere]]` and `[text](#zork)` gives a page that shows the first one as plain text and
  links to an anchor that does not exist. `swc doc` says `doc ok`.
- Next: report a reference that has no target, several, or one that is not public, at its place in the comment or the
  page. Leave links to other sites alone.
- Done when: `swc doc --no-output-doc` fails on both, and accepts a reference to another module.
- Related: std.compiler.067, std.compiler.068

### std.compiler.072 — Reuse the work of what did not change between two builds

- Evidence: `swc build` starts from nothing. It parses the modules, the runtime included, checks them, and optimizes
  and writes all the code, so an edit of one line of `swagscope` costs its whole release build, about 10 s on
  Windows 11 on 2026-12-24. Only the scripts keep something: their code when nothing changed, and the syntax of the modules.
- Next: measure the share of each stage with `bench/edit-build-benchmark`. Then keep the machine code of a function
  under a key made of its IR, of the functions copied in it and of the options, and use the syntax cache of the scripts for
  `build`. Look at the semantic pass last.
- Done when: an edit in one body writes again only the functions that depend on it, the result is identical to a build
  from nothing, and a new option, compiler or target reuses nothing wrong.
- Related: std.compiler.013, std.compiler.030

### std.compiler.073 — Set a memory budget for the compiler

- Evidence: on Linux with two threads, `swc sema` of `gui` and its imports takes 450 MB at its peak, and the build of a
  script of one line that imports `core` 50 MB. Nothing sets a limit, and nothing reports a build that needs more than
  before. The largest builds, such as `swagscope` in release, were not measured for this entry.
- Next: measure the peak of `core`, `gui` and `swagscope` in release, and what holds the memory: trees, types, IR or code.
  Then free what a stage no longer needs.
- Done when: each of these builds has a limit that a command checks, and stays under it.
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
  `bin/unittests/native` unchanged. Give the size of the applications before and after.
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
- Done when: the loops of `bin/unittests/native/optimizer/widened_sums.swg` use vectors, with the same sums for every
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

### std.compiler.087 — Refuse a constant computed from the digits of an address

- Evidence: a constant that holds a whole address as a number is refused. One computed from it is not when it has other
  bits: `const A = cast(u64, "abc".buffer) >> 4`, or the low half of an address that a `#run` returns, depend on where the
  compiler put the text, without a message.
- Next: when a short evaluation converts an address to a number, run it again with its data elsewhere, and refuse a result
  that changes. A remainder by the alignment and a comparison with null then stay constants.
- Done when: both constants are errors, and the semantic pass of `std` costs no more time.
- Related: std.compiler.036

### std.compiler.088 — Keep a field apart from the elements of an array beside it

- Evidence: add `keepsInks: bool` after `hasCmykColorKey` in `Decoder` of
  `bin/std/modules/pixel/src/image/decode/jpg/jpg.swg`. `swc sema --module bin/std/modules/pixel` then reports a false
  `sanity_err_borrow_escape` at `return try decoder.renderImage(buffer)`, which the change does not touch.
- Evidence: the analysis of the views writes the address of `items[i].field` as a step and an offset modulo this step,
  and forgets where the array starts and ends. With a step of 32, the pointer of the field `metadata` has the same
  offset as a pointer of the elements, so it seems to show the decoder.
- Next: keep the bounds of the array with the step in `BorrowPlace`, from the type that the index is applied to. An
  address without known bounds stays as today.
- Done when: the change above compiles, and the time of `swc sema` on `gui` does not grow.
- Related: std.compiler.022, std.compiler.045
