# Compiler Module Backlog

This file owns `swcs`, the Swag compiler: the module `bin/std/modules/compiler` and the program
`tools/compiler/swcs`. Its design and its contracts are in
[docs/design/compiler/README.md](../docs/design/compiler/README.md). Only std.compiler.020 and 042 concern
`swc`, the C++ compiler it replaces, until `src/` is deleted. Where an evidence names `swc`, it is a result
that `swcs` has to reach, not work on `swc`.

### std.compiler.003 — Report where a syntax error came from

- Evidence: `parser_err_expected_token` and its family can say what was being parsed, in their `{because}` part.
  This module never fills it. The 91 sources of `bin/unittests/errors/{lexer,parser}` pass without it.
- Next: find the places of the parser where that fact helps, such as an argument list or a generic argument
  opened many lines above, and give it there.
- Done when: a source of `bin/unittests/errors/parser` checks the fact for each of these places.

### std.compiler.004 — Pass the whole language suite

- Evidence: `swcs suite -d bin/unittests/<suite> -bc release` is the measure. The 367 sources of `errors/sema` pass.
  Left: 3 rejected of `jit`, 4 rejected of `sema`, 5 of `safety`, 7 of `native`, 2 wrong of `errors/native`
  (`sema_err_constant_storage_not_static` never comes) and 15 of `sanity`.
- Evidence: the suite compares the identifier and the line of a message only. A throwaway script compared the rest with
  the errors of `swc` on `errors/sema`. Of 1220 errors, 86 have another text, 194 have other notes, 10 have other helps
  and 101 start at another place. Some of them are choices, which the design document lists; most are not.
- Next: align these texts and notes, report `sema_err_constant_storage_not_static`, then take the other sources one by one.
- Done when: the tool reports every source as passed, except those that the design document lists.
- Related: std.compiler.022, std.compiler.028, std.compiler.036

### std.compiler.009 — Pass every module of the test workspace, and hold all native libraries

- Evidence: 35 of the 39 modules of `bin/unittests/workspace` tried in release on Linux pass their tests.
  `borrow_field_consumer`, `owns_field_consumer` and `verify_expectations` expect messages of std.compiler.022.
  In `artifact_shared_jit_consumer`, a `#run` calls a module linked as a shared library, and the assertion on
  the shared context does not hold. `runtime_context_dynamic_consumer` is in std.compiler.026.
- Evidence: the C++ part of `tools/compiler/test-native-link.py` runs, but the tool then looks for a file in the
  output directory while the program of `swcs run` starts in the current one.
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

- Evidence: with `-bc release`, on a shared machine, over about 30 programs written like real ones (codecs, hashes,
  parsers, containers, images), clang 18 `-O2` is 1.12 times faster, mostly where it vectorizes and this module does
  not: a color conversion, an image resize and ChaCha20.
- Evidence: short loops over a few elements and a `switch` over a short sequence that repeats, which jumps through a
  table, can be 1.5 times slower than a chain of comparisons.
- Next: measure all of it again on a quiet machine, with the runs of the compilers interleaved: one
  measure on a loaded machine is wrong by up to 40%. Then take the largest gap first, and add the transformation
  that closes it.
- Done when: each program of `bench/codegen-benchmark` runs within 10% of the time of the best C compiler, or an entry
  of this file explains the gap.

### std.compiler.013 — Compile the sources of a module in parallel

- Evidence: the driver reads, lexes and parses the sources of a module on `Core` jobs, with the same
  output for any number of workers. Its scaling was only measured on a loaded machine. The semantic
  pass runs on one thread.
- Next: measure the scaling of the parsing on a quiet machine, then design the
  semantic tables so that their content does not depend on the order of the jobs.
- Done when: the semantic pass of `bin/std/modules/core` takes less than half the time with eight workers, and builds
  with 1 and 8 workers give identical files.

### std.compiler.015 — Give the documentation the types that only a compilation knows

- Evidence: `swcs doc` writes the pages of `bin/std` and `bin/reference`. Nothing implements `ISemantics`, so a type
  that only a compilation knows gives no link: `settings.setQuality(.High)`, in a block that computes a constant of
  `prism`, is the known case.
- Evidence: the pages of `bin/help` were not written again since `swcs` became the compiler of the repository.
  std.compiler.020 lists the texts to settle first.
- Next: write `bin/help` with `python tools/tool.py docs` once these texts are settled, then implement `ISemantics`
  over the semantic layer.
- Done when: `bin/help` is written by `swcs`, with that link.
- Related: std.compiler.020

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

- Evidence: decisions of the owner. `swcs` is the compiler of the repository, and keeps this name. It fuses the
  multiplications in `release`, and records every golden image. `src/` stays as a fallback until the known
  differences are settled, then goes away. No compiler is stored in the repository: a published release holds the
  base that builds the current sources, `tools/compiler/swcs-base.json` pins it, and it is replaced only when
  the sources need a newer one.
- Evidence: everything that serves only the C++ compiler is under `src/`: its project, its build tools, its backlog
  and its coding rules. Outside it, `tools/tool.py`, `tools/linux.py`, `tools/linux-tests.py`, `tools/windows_tools.py`,
  `tools/setup.sh` and `tools/README.md` still name it.
- Evidence: `python3 tools/tool.py setup` only finds `bin/swc` on Linux without `--compiler`. It needs the directory of
  the installed `swcs`.
- Evidence: `performance.md` and the table of `README.md` give figures measured with the C++ compiler, and link to its
  backlog, as `why-swag.md` does. `why-swag.md` shows `sanity_err_collection_mutated`, which `swcs` does not find
  yet (std.compiler.022).
- Evidence: in release, `Wnd.destroyNow` of `gui` loops for ever on a window that waits to be destroyed, where
  devmode asserts.
- Next: settle std.compiler.022, 028, 036, 038, 039 and 040, then these texts and tools. Measure the figures of
  `performance.md` again with `swcs`.
- Done when: `src/` is removed, no tool, instruction or page names it, and a clean checkout builds `swcs` and every
  workspace.
- Related: std.compiler.015, std.compiler.035, std.compiler.042

### std.compiler.022 — Report the errors that need the values of a program

- Evidence: 49 of the 64 sources of `bin/unittests/sanity` pass. The others mostly expect
  `sanity_err_borrow_invalidated`, for a view read after its owner has changed, or the notes that say where a
  view was taken and where a loop reads its collection. `sanity_err_collection_mutated` is not reported yet.
- Evidence: `docs/design/compiler/README.md` states where the analysis runs.
- Next: write the invalidation messages with these notes, then `sanity_err_collection_mutated`.
- Done when: every source of `bin/unittests/sanity` passes, and `core` gives no false error.
- Related: std.compiler.004, std.compiler.020

### std.compiler.023 — Settle the options of the published interfaces

- Evidence: `--import-api-module`, `--import-api-dir`, `--import-api-file` and `--export-api-dir` do not exist. They
  only have a meaning with the published interfaces of std.compiler.026.
- Next: take the decision of std.compiler.026, then add these options or remove the last texts and tools that name them.
- Done when: no document or tool names an option that `swcs` refuses.
- Related: std.compiler.026

### std.compiler.024 — Run long compile-time evaluations as machine code

- Evidence: most of the 1261 evaluations of the semantic pass of `core` run a few instructions, and four run
  millions. The P-256 table alone charges 38 million, after the fusion of instructions. The interpreter
  spends about 3 ns on each, and a third of that finds the next one, so fusing more brings little.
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

### std.compiler.026 — Export the public API of a module from its shared library

- Evidence: `swcs build -mf bin/std/modules/core -ak shared-library -bc release` writes a library that
  exports 2 symbols and has 550 KB of code. Only `#[Swag.Exported]` functions leave the library of swcs, so no program can link with it.
  A program that swcs builds takes in the sources of the modules it imports, and does not need this.
- Evidence: a library loaded at run time holds its own runtime, so `Swag.getContext()` is not the one of the program
  that loads it. The consumer `runtime_context_dynamic_consumer` of `bin/unittests/workspace` states that both share
  it, and looks for the symbols by the names that `swc` made, such as `__swc_api_<module>__ctx_dynamic_read_context`.
  With the names of swcs and without the comparison of the contexts, it passes on Linux in release and devmode.
- Next: decide whether a module still needs a library of its own, now that a program with all of core is
  built in two to four seconds. If it does, export the public functions, and the descriptions that an
  importer reads in place of the sources.
- Done when: a program built against the shared library of core, without its sources, runs its tests.
- Related: std.compiler.009

### std.compiler.027 — Refuse the result of a function of a namespace as a receiver

- Evidence: for `mtd get()` without `const`, `D.make().get()` is refused, because the result of a
  function cannot be changed. `N.D.make().get()`, with the namespace `N` in front, is accepted.
- Next: find the type through the whole path of names when the receiver of a call is checked.
- Done when: both forms give `sema_err_cannot_cast_const` at the call.

### std.compiler.028 — Account for the wrong sources of `bin/unittests/native`

- Evidence: `swcs suite -d bin/unittests/native` reports four sources whose assertion does not hold, on Linux and on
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
- Related: std.compiler.022, std.compiler.023, std.compiler.024

### std.compiler.032 — Say what ends the global variables of a program

- Evidence: `swcs` does not run `opDrop` for a global variable. The runtime has `__dropGlobalVariables`, which
  reads `Swag.globalsToDrop()`, but nothing calls it, and the reference only promises the `#drop` functions. `swcs`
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

### std.compiler.035 — Record the last golden images with `swcs`

- Evidence: decision of the owner: `release` fuses the multiplications, and every golden image comes from `swcs`. 202
  images were recorded again on Linux for that reason alone, and Windows passes them.
- Evidence: the four video images `menus.video.frame.paper`, `menus.video.options`, `menus.video.subtitles.fr.paper`
  and `viewer.video.shortcuts.ink` do not depend on the fusion. The images of `prism` were not all compared.
- Next: compare the images of `prism` file by file, and explain the four video images.
- Done when: every golden pass of the repository is green with `swcs` on both systems.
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

- Evidence: on Windows 11, in release, `swagscope.exe` has 89.2 MB, against 43.8 MB with `swc`. The code is
  close, 31.9 MB and 26.1 MB. The constants are not: `.const` has 54.7 MB, against 15.3 MB.
  `swagcapture` has 33.4 MB and 25.0 MB for the same reason, and `swagvault` is smaller with `swcs`, 9.3 MB and 15.1 MB.
- Evidence: about 36 MB of these constants, from the third to the 38th megabyte of `.const`, are zeros for 81 to 96 %.
  Runs of zeros of the same length come back many times: at least eleven of 51567 bytes, one every 3.7 MB for most,
  and at least eight of 49391 bytes. The section compresses to 6 MB. The likely cause is the initial value of large
  structures, written whole for each structure that holds another one, but no type was identified.
- Next: name the constants above 64 KB with their type. Then clear the memory and write only the fields that are not
  zero, or share the image of a structure that another one contains.
- Done when: `.const` of `swagscope` is under 16 MB, and the start of the program is not slower.
- Related: std.compiler.020

### std.compiler.038 — Release the storage of a caught error on Windows

- Evidence: on 2026-12-24, on Windows 11 in release, two native tests fail with `swcs` because blocks remain after a
  `catch ... into`: `bin/std/modules/win32/tests/cases/functional/errors.swg:29` (line 88) and
  `bin/std/modules/core/tests/cases/functional/thread/event.swg:122` (line 227).
  Run `python tools/tool.py std test win32 -bc release`.
- Evidence: `bin/std/modules/prism/tests/cases/functional/usd.memory.swg:143` failed once with `each run keeps blocks`
  in the whole suite of `prism`, and passes alone.
- Next: count the blocks before and after one `catch failWinError(...) into`, and find which value is not dropped.
- Done when: the three tests pass with `swcs`.

### std.compiler.039 — Index the one-element array that ends a Windows structure

- Evidence: `bin/std/modules/core/src/filesystem/watcher.win32.swg:200` stops with `index is outside the collection` in
  a program of `swcs`, in release. It takes `ref info.FileName[0]`, where `FileName` is a `[1] WCHAR`. The test
  `explorer.swg:242` of `swagscope` ends there, and hides the tests that follow it.
- Next: reduce it to `ref p.items[0]` on a `*const` structure, then look at the bound that the guard compares.
- Done when: `python tools/tool.py apps test swagscope -bc release --test-file explorer.swg` passes.

### std.compiler.040 — Follow an HTTP redirect on Windows

- Evidence: `bin/std/modules/net/tests/cases/functional/http.swg:167` ends with `uncaught runtime error
  [[Net.NetworkError]]` at line 176 with `swcs`, on Windows 11 in release.
- Next: print the code of the error, then compare the call of WinHTTP that fails.
- Done when: `python tools/tool.py std test net -bc release` passes.

### std.compiler.042 — Keep the outputs of the two compilers apart

- Evidence: `swc` and `swcs` write a module in the same `.output` directory. After `swcs` built `std`, `swc` takes the
  library of `win32` for its own and stops with `cannot resolve external symbol '__swc_rt_stage_c26d131b'`, even with
  `--rebuild`. It passes once `bin/std/.output/win32` is removed.
- Next: use one compiler in a checkout until `src/` is removed.
- Done when: `src/` is removed.

### std.compiler.043 — Take over the entries of `swc` that hold for this compiler

- Evidence: the entries of [src/backlog/](../src/backlog/README.md) are deleted with `src/`. Many describe the C++
  sources, but others describe the language or a command, whichever compiler offers it: `compiler.command.*`,
  `compiler.query.*`, compiler.build.005, 016, 027, 083, 119 and 120, compiler.safety.007, 033, 034, 038 to 040 and 044 to 049,
  compiler.frontend.007 and 017, and compiler.optimization.106 to 124.
- Next: test each one on `swcs`. Write the ones that hold in this file, and leave the others where they are.
- Done when: no entry of `src/backlog/` describes a wish or a problem that this file lacks and `swcs` has.
- Related: std.compiler.020

### std.compiler.044 — End a script with a window on SIGTERM

- Evidence: on 2026-12-24, in WSL, `swcs examples/scripts/flappy.swgs` stays open after SIGTERM, with `timeout 8`, and only
  SIGKILL ends it. `/proc/<pid>/status` shows that a handler catches the signal, although `backend/faults.linux.swg`
  installs none for it.
- Next: find which library installs the handler, with `strace -e rt_sigaction`, and whether the built program does the same.
- Done when: SIGTERM ends a script and a native program with a window.
