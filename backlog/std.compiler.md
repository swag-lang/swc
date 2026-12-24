# Compiler Module Backlog

This file owns `std/compiler`, the Swag compiler written in Swag, until it replaces the C++ compiler
in `src/`. Its design, its contracts and the stages of the replacement are in
[docs/design/compiler/README.md](../docs/design/compiler/README.md). Defects of the C++ compiler stay
in [src/backlog/](../src/backlog/README.md).

### std.compiler.001 — Make the comparison with the C++ front end a repository command

- Evidence: the tokens, the trees and the diagnostics of this module were compared with those of the
  C++ compiler on the 8367 Swag sources of the repository, with throwaway programs and a patched C++
  parser. Tokens were identical, and so were the trees of the 8344 sources that the C++ compiler
  parses. Nothing repeats that comparison when either front end changes.
- Next: add a dump of tokens and nodes to `swc syntax`, then a tool under `tools/compiler/` that
  prints the first difference in each file.
- Done when: the command passes on `bin/` on both hosts, and the known differences are listed in it.
- Related: std.compiler.002

### std.compiler.002 — Match the last parser diagnostics of the C++ compiler

- Evidence: the errors differ in 3 of the 8367 sources, by the length of the marked range only:
  `lex_err_string_eol`, `parser_err_empty_case` and `parser_err_unexpected_token` on a string of
  several lines. In 18 other sources of the error suites, this module also parses after a lexical
  error, where the C++ compiler stops.
- Evidence: every source of `bin/unittests/errors/{lexer,parser}` reports its expected identifiers on
  their lines.
- Next: decide which range is better in each case and align the other compiler.
- Done when: the ranges are the same, or the design document lists the ones that differ.
- Related: std.compiler.001, std.compiler.003

### std.compiler.003 — Report where a syntax error came from

- Evidence: the C++ messages carry what this module drops. `parser_err_expected_token` and its family
  have a `{because}` part that states what was being parsed, and `lex_err_string_eol` has a note at
  the opening quote.
- Next: list the messages whose C++ form holds more facts, and restore the note of
  `lex_err_string_eol` first.
- Done when: each syntax error gives at least the facts of its C++ form, and a test compares the
  templates of `src/diagnostics/diagnosticid.swg` with `src/Support/Report/Msg/`.
- Related: std.compiler.002

### std.compiler.004 — Measure semantic coverage against the language suite

- Evidence: a throwaway program lowered each source of `bin/unittests/sema`, `jit` and `native` that
  expects no diagnostic alone, then ran it in the interpreter and as optimized machine code. Of 1976
  sources, 776 passed with the 1599 tests they hold, none gave a wrong result, and 1200 were refused.
  The first causes are generics, compile-time execution, type information, interfaces, ownership hooks
  and macros. The sources of `bin/unittests/errors` were not measured.
- Next: write the tool that runs the pass on each of these sources and prints one line per file:
  passed, refused with the first unsupported construct, or wrong. Commit no list of exceptions; the
  output is the measure.
- Done when: the tool reports every source as passed, with the expected diagnostics of the error
  sources.
- Related: std.compiler.005, std.compiler.006, std.compiler.007, std.compiler.008

### std.compiler.005 — Instantiate generic functions and types

- Next: choose the identity of an instance (declaration and canonical arguments), then check the body
  of a generic function once per instance, with constraints evaluated before the body.
- Done when: `bin/unittests/sema/generics` passes, two uses with the same arguments share one
  instance, and an endless instantiation ends with a diagnostic.
- Evidence: the standard library cannot be compiled without them: `Array`, `HashTable` and `String`
  formatting are generic.
- Related: std.compiler.004, std.compiler.008

### std.compiler.006 — Expand macros, mixins and `#code` blocks

- Next: decide how an expanded node names both its definition and its call site, since a tree node
  holds one token. Then bind `#code` parameters, `#inject` and its `break` and `continue`
  replacements.
- Done when: the macro and mixin sources of `bin/unittests/sema` and `bin/unittests/native` pass, and
  an error inside an expansion shows both places.
- Related: std.compiler.004, language.design.060, language.design.061

### std.compiler.007 — Lay out interfaces and type information

- Next: write the layout of the interface tables and of the `Swag.TypeInfo` records as the runtime
  declares them, and emit them as module data with relocations.
- Done when: `bin/unittests/sema/interfaces` and `bin/unittests/sema/reflection` pass, and the records
  of a type are byte-identical to those of the C++ compiler, addresses aside.
- Related: std.compiler.004, compiler.codegen.017, compiler.build.061

### std.compiler.008 — Run code at compile time

- Evidence: `#run`, `#static if`, `#assert` and the setup block of `module.swg` execute code of the
  program while it is compiled. The module itself uses `#run` for its keyword table.
- Next: evaluate a constant expression by lowering it to an IR function and running that function in
  the interpreter, with a limit on steps and on memory.
- Done when: `bin/unittests/jit` passes with compile-time code run by the interpreter, and an endless
  `#run` ends with a diagnostic at its call.
- Related: std.compiler.004, std.compiler.009

### std.compiler.009 — Compile the runtime and link modules

- Evidence: a program needs `bin/runtime`, and a real one imports modules. The driver compiles a
  module with those behind its imports, from their sources and in one program, under the visibility rules
  of the reference. It reads literal settings from the `#run` of `module.swg` and refuses any other setup
  code. 7 of the 40 modules of `bin/unittests/workspace` pass their tests.
- Evidence: foreign functions with the C convention of Linux run in the interpreter, in the JIT and in an
  executable, with structures and variable arguments. The sources of `linux` have no error left; its
  tests lack the synchronization types of the runtime.
- Evidence: a function of the program that follows the C convention cannot take or return a structure,
  nor be called by C from the interpreter. The Swag and Windows conventions, the vectors and the foreign
  functions at compile time are missing.
- Evidence: a Linux program holds the C and C++ objects of the archives that `link` names, with their constructors, their
  destructors and their exceptions, and `-ak static-library` writes an archive. The C++ part of
  `tools/compiler/test-native-link.py` runs, but the tool then looks for a file in the output directory while the
  program of `swcs run` starts in the current one. A program for Windows with an archive is refused.
- Evidence: plain and tagged unions are laid out, built, compared and proven. A plain union can have one field
  with a `opDrop`, `opPostCopy` or `opPostMove`, which it always applies; several are refused, and so is a constant
  of a union that replaces only a part of an address (`bin/unittests/native/types/union_constant_relocations.swg`).
- Evidence: a read of a `late` value is checked each time a path has not proven it, and ends with the message
  of any null address instead of one that names the `late` value. A variable declared `tls` is refused.
- Evidence: the attributes `Swag.Deprecated`, `Swag.Signal`, `Swag.DynCast`, `Swag.PrintMicro` and
  `Swag.PrintAst` are refused in a program. The copy of a `DynCast` value must take the identity of its new
  type first (`bin/unittests/jit/types/dynamic_storage.swg`).
- Next: compile the sources of `bin/runtime` as part of a program, and take the errors of `core` in order.
- Done when: `bin/std/modules/core` compiles from its sources, and `bin/unittests/workspace` passes.
- Related: std.compiler.008, compiler.build.120, platform.portability.003

### std.compiler.010 — Emit native objects and executables

- Evidence: `compileProgram` and `buildNative` write ELF objects, executables, position-independent
  executables and shared libraries, with unwind tables, and no linker. The 365 sources of
  `bin/unittests` that the semantic pass accepted at that time all ran as executables. The constants of a compiled source stay writable, because `lowerSources` does not place them
  first in the module data.
- Evidence: they also write PE executables, libraries and COFF objects, from any host. Under Wine 9, such programs
  print, read their arguments and stop on a trap, `longjmp` crosses their frames, and MinGW links the objects.
  A Windows executable has an icon, a version and a manifest, which the functions of Windows read there, and
  MinGW and `lld-link` link C with the `.lib` of a shared library.
- Evidence: `swcs suite -d bin/unittests/native` passes 1209 sources under Wine and 1205 on Linux. The only
  difference caused by Windows is a call of a foreign function at compile time.
- Next: run the same suites on a real Windows.
  Let `lowerSources` return the size of its constants.
- Done when: `bin/unittests/native` passes from executables and shared libraries emitted on Linux and
  Windows.
- Related: std.compiler.009, std.compiler.011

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
- Related: std.compiler.010

### std.compiler.012 — Reach the generated code of the C++ backend

- Evidence: with `-bc release`, on a shared machine, the geometric mean of the run times against `swc` is
  0.57 over 346 cases taken from `bin/unittests/native`, and about 0.8 over 30 programs written like real ones
  (codecs, hashes, parsers, containers, images). On those 30, clang 18 `-O2` stays 1.12 times faster, mostly where it
  vectorizes and this module does not: a color conversion, an image resize and ChaCha20.
- Evidence: short loops over a few elements are still slower than with `swc`, up to 1.5, for the tests
  made before the vector loop. A `switch` over a short sequence that repeats is at 1.5, as `swc` compares
  where this module jumps through a table, which wins on other data.
- Next: measure all of it again on a quiet machine, with the runs of the compilers interleaved: one
  measure on a loaded machine is wrong by up to 40%. Then take the largest gap first, and port the transformation
  that closes it, not the pass that contains it. Measure `core` as soon as this compiler builds it.
- Done when: each program of `bench/codegen-benchmark` runs within 10% of the time of the C++
  Release build, or the entry of `compiler.optimization.md` that explains the gap is linked here.
- Related: std.compiler.010

### std.compiler.013 — Compile the sources of a module in parallel

- Evidence: the driver reads, lexes and parses the sources of a module on `Core` jobs, with the same
  output for any number of workers. Its scaling was only measured on a loaded machine. The semantic
  pass runs on one thread.
- Next: measure the scaling of the parsing on a quiet machine, then design the
  semantic tables so that their content does not depend on the order of the jobs.
- Done when: the build of `bin/std/modules/core` scales with the workers at least as the C++ compiler
  does, and builds with 1 and 8 workers give identical files.
- Related: compiler.build.007, compiler.build.124

### std.compiler.015 — Move the documentation to the new tree

- Evidence: `swcs doc` writes the 23 files of `swc doc` for `bin/std` and `bin/reference`. They were the
  same, one link aside, before the defects listed in `docs/design/compiler/README.md` were corrected.
  `bin/help` still comes from `swc doc`. Nothing implements `ISemantics`, so a type that only a
  compilation knows gives no link.
- Next: implement `ISemantics` over the semantic layer, then run `python tools/tool.py docs` with `swcs`.
- Done when: `bin/help` is written by this module.
- Related: std.compiler.004, compiler.command.doc.010

### std.compiler.016 — Bound the recursion that a source can ask for

- Evidence: `swc syntax` of the C++ compiler crashes on a constant inside 20000 nested parentheses.
  The parser of this module stops at `ParseOptions.maxNesting` with `parser_err_nesting_too_deep`,
  and its default fits a 512 KiB stack. A chain such as `a + a + a` is read by a loop but still makes a
  tree as deep as it is long, which a later pass walks. A declaration with a `#fwd` parameter is
  parsed twice, so nesting them doubles the work at each level.
- Next: bound the depth of the passes that walk the tree, and parse a nested `#fwd` declaration a
  bounded number of times.
- Done when: sources with a million nested or chained constructs of each kind end with a diagnostic
  in every layer, on a thread with a 512 KiB stack.
- Related: std.compiler.004

### std.compiler.017 — Validate the x64 JIT on Windows

- Evidence: under Wine 9, `swcs.exe` runs programs with the JIT, which call C with structures, extra arguments and
  callbacks from other threads, and report a trap or a stack overflow. 395 sources of `bin/unittests/jit` pass, and
  399 on Linux. Its code has no unwind table (`RtlAddFunctionTable`).
- Evidence: on 2026-12-23, on Windows 11, the 2398 tests of the module pass in Release and in `devmode`. They
  had never linked there. One fault was in the module: the text of the Windows runtime had an unused parameter,
  which the analysis refuses. `lowerRuntime` only asserts that its text has no error, so `swcs` in Release hid it.
- Evidence: on 2026-12-23, on almost the same sources, `swcs suite` passes 401 sources of `bin/unittests/jit` on
  Windows 11 and 405 on Linux.
- Evidence: on 2026-12-23, Windows 11 and Ubuntu 24.04 compared on the same sources. Four sources pass on Linux
  only, and none on Windows only. All four hold `#global if #os == Swag.TargetOs.Windows`, so Linux passes them
  without reading them. No source that both systems compile gives two results.
- Evidence: under Wine 9, all of them pass since an evaluation at compile time can call a foreign function, and the
  two systems pass the same 405 sources.
- Evidence: on 2026-12-24, on Windows 11, the 3230 tests of the module pass in release. `swcs suite` passes 430
  sources of `bin/unittests/jit` with 4 rejected, 1287 of `native` with 4 rejected and 5 wrong, and 53 of `safety`
  with 1 refused, 2 rejected and 2 wrong. The compiler that `swc` built and the one that `swcs` built give the same
  counts, and the first, second and third generations are identical files.
- Evidence: two of the wrong sources are in no entry of this file: `native/runtime/allocator.swg:672`, and
  `safety/value_borrow_allocator.swg`, which panics on a write of 32 bytes over 24 borrowed bytes.
- Evidence: on Linux, `allocator.swg` passes, since the check of line 672 is for a program of Windows only: the call
  stack that the allocator records there is empty. `value_borrow_allocator.swg` fails on both systems.
- Next: find why a program for Windows records an empty call stack, then correct `value_borrow_allocator.swg`. Then
  let the suite count apart a source that its `#global if` leaves out.
- Done when: the tests of the module pass on Windows in Release and in `devmode`, the same sources pass on both
  systems, and a trap in JIT code returns to the host on Windows 11.
- Related: std.compiler.010

### std.compiler.019 — Build the compiler with itself

- Evidence: `swcs` builds itself for Linux and, from either system, for Windows, in about 1.6 s. Under Wine, the
  Windows program builds a second generation, which builds an identical third one.
- Evidence: on 2026-12-23, on Windows 11, the `swcs` that `swc` builds makes a first generation, and the first,
  the second and the third generations are identical files. Each build takes 0.5 s.
- Evidence: the `swcs` that swc builds is not equal to its next generations. Its evaluation at compile time uses the
  code that swc generates, so it repeats the defect of compiler.codegen.060, and its first generation does not.
- Next: add this check to the repository health campaign, and run the suites with the first generation too.
- Done when: the second and the third generation are identical files on each host, and that check is
  part of the repository health campaign.
- Evidence: the module uses only what `core` and the language offer, so it is its own first large
  program.
- Related: std.compiler.009, std.compiler.010, std.compiler.013, compiler.build.083

### std.compiler.020 — Ship this compiler and retire the C++ sources

- Evidence: decision of the owner: `master` moves to `swcs` as soon as every application of `bin/apps` works when
  `swcs` compiles it, tried on Linux first. Debug information, `new`, `fix`, `info`, `smoke`, the sanity analysis
  and the wording of the errors can follow the switch. The three applications were driven on a
  Linux display, compiled by `swcs` in release: `swagvault` creates and mounts a vault that returns the files written
  in it, `swagcapture` captures the screen and draws on it, and `swagscope` shows images, code, Markdown, PDF, fonts,
  sound, archives and a scene. They end with exit code 0.
- Evidence: on 2026-12-24, on Windows 11, the three applications build in release with the `swcs` that `swcs` built,
  start, draw their window and end with exit code 0. `swagscope --review-viewers` opens the fixtures of its 29 viewers.
  Seven documents (PDF, C++, DOCX, a refused glTF, XLSX, SVG and Markdown) give the same picture as the program of
  `swc`, on one point in 25, and a glTF scene draws with OpenGL. No vault was mounted, nothing was captured, and the
  tests of the applications were not run with `swcs`.
- Evidence: a whole release build on Windows 11, with every module it imports, takes 10 s in place of 80 s for
  `swagscope`, 3.9 s in place of 49 s for `swagcapture`, and 1.6 s in place of 33 s for `swagvault`. `swc` also
  writes the shared library of each module during that time.
- Evidence: these files exist only for the C++ sources: `src/`, `swc.sln`, `swc.vcxproj`, `swc.manifest`,
  `.clang-format`, `tools/linux-build.py`, `tools/linux-host.py` and the `compiler` command of
  `tools/windows_tools.py`. These name them and need an edit: `tools/tool.py`, `tools/linux-tests.py`,
  `tools/setup.sh`, `tools/linux.py`, `tools/README.md`, `AGENTS.md`, five skills with their `cpp-coding-rules.md`,
  `bin/PORTABILITY.md` and `how-to-build-swag.md`. No test reads `src/` any more.
- Evidence: decisions of the owner: the compilers at the root of `bin/` go away, and the golden images are recorded
  again with `swcs`. A release of the repository publishes one frozen `swcs` for each system, which builds the current
  sources. It is replaced only when the sources need a newer base. This replaces the earlier decision to publish none.
- Evidence: on 2026-12-24, on Linux in release with the JIT, only golden images fail in the applications: 9 of
  `swagvault`, 55 of `swagcapture` and 98 of `swagscope`. The functional tests in devmode, the desktop integrations and
  the applications as native test executables were not run on that commit. std.compiler.035 describes the images.
- Evidence: on 2026-12-24, with `SWC_COMPILER` set to `swcs`, these commands of `tools/tool.py` pass: `unittests` lexer,
  parser and jit, `reference test`, `examples test`, `tests smoke`, `docs` and `scripts`. The sema, native, safety and
  workspace suites fail on sources that std.compiler.004, 022, 028 and 036 cover. `std test` stops at `net`, whose UDP
  tests need IPv6. `coverage`, `goldens` and `integrations` were not run.
- Evidence: the switch began on 2026-12-24 by decision of the owner. The Windows session has `tools/` and its README:
  the cloud session has no unfinished work there. The cloud session keeps the compiler module, std.compiler.036, the
  golden images, and the texts outside `tools/` (`AGENTS.md`, the skills, the web pages, `bin/PORTABILITY.md`).
- Evidence: `swcs` finds the runtime and `std` from its own directory and the ones above it, so an ignored directory of
  the checkout such as `tools/compiler/swcs/.output` works. It does not read `SWAG_PATH`. A machine without a frozen
  `swcs`, such as a new cloud session, needs the build from the history described below, on Linux too.
- Evidence: decision of the owner on 2026-12-24: `swcs` keeps the fusion of multiplications, and records every golden
  image from now on. The Linux session records the shared ones; Windows only records its own, if some differ.
- Evidence: on 2026-12-24, on be574a2a on Linux, the functional tests of the applications pass as native executables:
  `swagvault` and `swagcapture` in release and in devmode, and `swagscope` in release, in parts. The test
  `functional/commandpresentation.swg` of `swagscope` did not always end: a notebook closed while it loads received its
  document and destroyed a view twice, with `swc` too. `Panel.showReading` now ignores a closed panel. In release,
  `Wnd.destroyNow` still loops for ever on a window that waits to be destroyed, where devmode only asserts.
- Evidence: `python tools/tool.py swcs` builds the current sources from the base until two results in a row are
  identical, then installs them in `tools/compiler/swcs/.output`, which the other commands use by default. On Windows
  it takes 2.5 s when the base is a `swcs`. `swc` is the base until `tools/compiler/swcs-base.json` pins a release.
- Evidence: everything that serves only the C++ compiler is under `src/`: its project, its build tools in
  `src/tools/` and its backlog in `src/backlog/`.
- Evidence: decision of the owner on 2026-12-24: the compiler keeps the name `swcs` after the C++ one is deleted.
  `AGENTS.md`, the skills, `README.md`, the language reference and the web pages now say so. The names that sources and
  tools hold do not change: `.swc-format`, `swc-format off`, `swc-expected-error`, `SWC_COMPILER` and the repository.
- Evidence: the web pages tell to run `tool.py swcs`, then `tool.py setup`. On Windows, `setup` still adds `bin` to the
  `PATH`, and on Linux it only finds `bin/swc` without `--compiler`: both need the directory of the installed `swcs`.
- Evidence: `performance.md` and the table of `README.md` still give the figures of `swc`, and `why-swag.md` shows
  `sanity_err_collection_mutated`, which `swcs` does not find yet: it runs that program instead (std.compiler.022).
  `bin/help` is generated again when these are settled.
- Evidence: on 2026-12-24, the files of the release `swcs-0.1.1198` are built from commit `124703986c` and wait for the
  owner to publish them. Each packaged compiler runs a script that imports `core`, and each application starts and ends
  with exit code 0, in release and in devmode, on Windows 11 and in WSL.
- Next: publish that release and commit its pin, as `tools/README.md` describes, then finish the
  functional tests of the applications and of `std` (std.compiler.038 to 040).
  Close std.compiler.035 before the golden images are recorded. Read the entries of `compiler.*.md` once: each one either still holds for `swcs` or goes with the C++ sources.
- Done when: `src/` is removed with its projects, its tools and its rules in `AGENTS.md` and `.agents/skills/`, and
  a clean checkout builds `swcs` and every workspace.
- Related: std.compiler.012, std.compiler.015, std.compiler.017, std.compiler.019

### std.compiler.022 — Report the errors that need the values of a program

- Evidence: the C++ compiler has 22 `sanity_err_*` messages, for example a collection that changes while a
  loop visits it. This module has the eight that need the values of one function (null, division, bounds,
  domains and moved values) and the four of the views that escape, and 36 of the 64 sources of
  `bin/unittests/sanity` pass.
- Next: write the release messages, then the invalidation ones. They also read a view after its owner has
  ended, which the escape messages leave out. `docs/design/compiler/README.md` states where the analysis runs.
- Done when: every source of `bin/unittests/sanity` passes, and `core` gives no false error.
- Related: std.compiler.004, std.compiler.020

### std.compiler.023 — Offer the commands that only the C++ compiler has

- Evidence: `swcs` has all the commands of `swc`. The shared commands still lack `--import-api-module`,
  `--import-api-dir`, `--import-api-file` and `--export-api-dir`, which come with the published interfaces of std.compiler.026.
- Next: add these options with their entries, then run the tasks of `tools/tool.py` with `swcs`.
- Done when: `tools/tool.py` runs every task of the repository with `swcs` in place of `swc`.
- Related: std.compiler.009, std.compiler.015, std.compiler.020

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
  exports 2 symbols and has 550 KB of code. The one that swc writes exports 8499 symbols and has 2.4 MB
  of code. Only `#[Swag.Exported]` functions leave the library of swcs, so no program can link with it.
  A program that swcs builds takes in the sources of the modules it imports, and does not need this.
- Evidence: a library loaded at run time holds its own runtime, so `Swag.getContext()` is not the one of the program
  that loads it. The consumer `runtime_context_dynamic_consumer` of `bin/unittests/workspace` states that both share
  it, and looks for the symbols by the names that swc makes, such as `__swc_api_<module>__ctx_dynamic_read_context`.
  With the names of swcs and without the comparison of the contexts, it passes on Linux in release and devmode.
- Next: decide whether a module still needs a library of its own, now that a program with all of core is
  built in two to four seconds. If it does, export the public functions, and the descriptions that an
  importer reads in place of the sources.
- Done when: a program built against the shared library of core, without its sources, runs its tests.
- Related: std.compiler.021.

### std.compiler.027 — Refuse the result of a function of a namespace as a receiver

- Evidence: for `mtd get()` without `const`, `D.make().get()` is refused, as in swc, because the result of a
  function cannot be changed. `N.D.make().get()`, with the namespace `N` in front, is accepted.
- Next: find the type through the whole path of names when the receiver of a call is checked.
- Done when: both forms give `sema_err_cannot_cast_const` at the same place as swc.

### std.compiler.028 — Account for the three wrong sources of `bin/unittests/native`

- Evidence: `swcs suite -d bin/unittests/native` reports three sources whose assertion does not hold, on Linux and on
  Windows alike, so neither comes from the system.
- Evidence: `operators/fresh_aggregate_ownership.swg:24` counts lifecycle calls that this compiler avoids. The
  difference is intended and described in `docs/design/compiler/README.md`.
- Evidence: `lifecycle_return_storage_local.swg:45` counts the moves of a returned local. This compiler makes one
  move where `swc` makes none, for locals of separate scopes and for a local that a closure captures by `ref`.
  In one other case it makes none and `swc` makes one. The values are right.
- Evidence: `runtime/error_storage.swg:261` counts the blocks that hold the errors of a thread after each level of
  handling. It expects 1 each time, as `swc` gives back an arena at each level, and finds 4, 6 then 7.
- Next: give back the storage of an error with the level that handled it. Build the returned local in the storage
  of the caller in the cases above. Then let the suite know an intended
  difference, so that it reports no wrong source.
- Done when: the suite reports no wrong source on both systems, without an assertion removed.
- Related: std.compiler.017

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
- Related: std.compiler.021, std.compiler.022.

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

- Evidence: neither compiler runs `opDrop` for a global variable. The runtime has `__dropGlobalVariables`, which
  reads `Swag.globalsToDrop()`, but nothing calls it, and the reference only promises the `#drop` functions. `swcs`
  ran them after every `#drop` until it broke the end of the applications: `Application.opDrop` hid its windows
  after `gui` had closed its connection.
- Next: choose one rule. Either remove `Swag.globalsToDrop()` and state that `#drop` is the only end, or run
  `opDrop` module by module, the importing module first, each one after its own `#drop`.
- Done when: the reference states the rule, and a test has a global variable whose type has `opDrop` in two modules.
- Related: std.compiler.020

### std.compiler.033 — Decide what a loop on a negative count does

- Evidence: the reference says that the count of `for count` must not be negative, but no check says so while the
  program runs. `for i in v.count` with `v.count == -3` runs no iteration with `swc`, in every configuration, and
  `swcs` does the same. A constant count is refused by both.
- Next: either check it under `Swag.Safety` with a message of its own, or state in the reference that a negative
  count runs no iteration.
- Done when: `bin/reference/modules/language/src/005_002_for.swg` and a test agree.
- Related: std.compiler.020

### std.compiler.034 — Fuse the multiplications that `swc` fuses in a release program

- Evidence: the test of `bin/std/modules/pixel/tests` in `image.exr.j2k.swg:29` accepts a relative distance of
  1e-3 after a second lossy pass. In a release executable of this compiler, one sample of 1360 is at 1.27e-3. The
  largest distance is 0.32e-3 with `swc`. In devmode, where nothing is fused, both compilers give 0.954e-3.
- Evidence: the release library of `pixel` has 3346 fused instructions with `swc`, and 1621 with this compiler.
- Next: find which products of the wavelet of JPEG 2000 are not fused, and why. Decide then whether the tolerance
  of the test, which the exact computation nearly reaches, is too small.
- Done when: the native tests of `pixel` pass in release with this compiler.

### std.compiler.035 — Explain the golden images that differ from those of `swc`

- Evidence: on be574a2a, 205 images differ on Linux: pixel 1, gui 42, `swagvault` 9, `swagcapture` 55 and `swagscope` 98.
  The fusion of multiplications is the only cause that is in `swcs`. On e2f2644e, every module was built with `swc` in a configuration that has the
  values of `release` but `fma`, and with a `swcs` that does not fuse: the images of pixel, gui and `swagcapture` are
  the same to the bit, and those of `swagscope` too, but for four video images. The hatches (31 levels) and
  `viewer.pptx.charts.areastacked.encre` (28) are among the equal ones. `swagvault` was only run with `swcs`, which
  then passes all its images.
- Evidence: the four video images are `menus.video.frame.paper`, `menus.video.options`, `menus.video.subtitles.fr.paper`
  and `viewer.video.shortcuts.ink`. `swc` misses them by up to 139 levels, with fusion or not, and `swcs` by one.
- Evidence: `resident.hub.encre.linux` and `resident.hub.keyboard.papier.linux` are older than the key caps: `swc`
  differs from them in the same way.
- Evidence: the "-0%" of `viewer.ods.chartcombos.paper`, `viewer.xlsx.chartcombos.paper` and
  `viewer.xlsx.chartgroups.encre` comes from `c - a * b` where `c` is the rounded product. Two roundings give zero, and
  one leaves the rounding error. `swc` gives the same remainder when the operands are parameters, and zero when they
  are fields, so no rule on the source can follow it. A `swcs` that never fuses a subtraction prints "0%", and 204
  images still differ.
- Evidence: without any fusion, 90 images differ instead of 205. In `bench/codegen-benchmark`, `nbody` then takes 8%
  more time, `mandel` 14% less, and the seven other kernels of floats the same time within 4%.
- Next: decide whether `release` fuses. Without it, `Math.mulAdd` still rounds once, and the "-0%" goes away. Then record the images that differ.
- Done when: each image that differs has a known cause, and the set is recorded with `swcs`.
- Related: std.compiler.020, std.compiler.034

### std.compiler.036 — Accept the programs that only `swc` compiles

- Evidence: these sources of `bin/unittests` pass with `swc` and fail here. `execution_lane`: a `#run` that changes a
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

- Evidence: on Windows 11, in release, `swagscope.exe` has 89.2 MB with `swcs` and 43.8 MB with `swc`. The code is
  close, 31.9 MB and 26.1 MB. The constants are not: `.const` has 54.7 MB, and `.rdata` of `swc` 15.3 MB.
  `swagcapture` has 33.4 MB and 25.0 MB for the same reason, and `swagvault` is smaller with `swcs`, 9.3 MB and 15.1 MB.
- Evidence: about 36 MB of these constants, from the third to the 38th megabyte of `.const`, are zeros for 81 to 96 %.
  Runs of zeros of the same length come back many times: at least eleven of 51567 bytes, one every 3.7 MB for most,
  and at least eight of 49391 bytes. The section compresses to 6 MB. The likely cause is the initial value of large
  structures, written whole for each structure that holds another one, but no type was identified.
- Next: name the constants above 64 KB with their type. Then clear the memory and write only the fields that are not
  zero, or share the image of a structure that another one contains.
- Done when: `.const` of `swagscope` is not larger than `.rdata` of `swc`, and the start of the program is not slower.
- Related: std.compiler.020, std.compiler.021

### std.compiler.038 — Release the storage of a caught error on Windows

- Evidence: on 2026-12-24, on Windows 11 in release, two native tests fail with `swcs` because blocks remain after a
  `catch ... into`: `bin/std/modules/win32/tests/cases/functional/errors.swg:29` (line 88) and
  `bin/std/modules/core/tests/cases/functional/thread/event.swg:122` (line 227). The first one passes with `swc`.
  Run `python tools/tool.py std test win32 -bc release`.
- Evidence: `bin/std/modules/prism/tests/cases/functional/usd.memory.swg:143` failed once with `each run keeps blocks`
  in the whole suite of `prism`, and passes alone.
- Next: count the blocks before and after one `catch failWinError(...) into`, and find which value is not dropped.
- Done when: the three tests pass with `swcs`.

### std.compiler.039 — Index the one-element array that ends a Windows structure

- Evidence: `bin/std/modules/core/src/filesystem/watcher.win32.swg:200` stops with `index is outside the collection` in
  a program of `swcs`, in release. It takes `ref info.FileName[0]`, where `FileName` is a `[1] WCHAR`. The test
  `explorer.swg:242` of `swagscope` ends there, and hides the tests that follow it. It passes with `swc`.
- Next: reduce it to `ref p.items[0]` on a `*const` structure, then look at the bound that the guard compares.
- Done when: `python tools/tool.py apps test swagscope -bc release --test-file explorer.swg` passes.

### std.compiler.040 — Follow an HTTP redirect on Windows

- Evidence: `bin/std/modules/net/tests/cases/functional/http.swg:167` ends with `uncaught runtime error
  [[Net.NetworkError]]` at line 176 with `swcs`, on Windows 11 in release. The 28 tests of the file pass with `swc`.
- Next: print the code of the error, then compare the call of WinHTTP that fails.
- Done when: `python tools/tool.py std test net -bc release` passes.

### std.compiler.042 — Keep the outputs of the two compilers apart

- Evidence: `swc` and `swcs` write a module in the same `.output` directory. After `swcs` built `std`, `swc` takes the
  library of `win32` for its own and stops with `cannot resolve external symbol '__swc_rt_stage_c26d131b'`, even with
  `--rebuild`. It passes once `bin/std/.output/win32` is removed.
- Next: decide whether to separate the outputs, or to accept this until `src/` is removed.
- Done when: a build of one compiler never changes the result of the other, or `src/` is removed.

### std.compiler.043 — Take over the entries of `swc` that hold for this compiler

- Evidence: the entries of [src/backlog/](../src/backlog/README.md) are deleted with `src/`. Many describe the C++
  sources, but others describe the language or a command, whichever compiler offers it: `compiler.command.*`,
  `compiler.query.*`, compiler.build.005, 016, 027, 083, 119 and 120, compiler.safety.007, 033, 034, 038 to 040 and 044 to 049,
  compiler.frontend.007 and 017, and compiler.optimization.106 to 124.
- Next: test each one on `swcs`. Write the ones that hold in this file, and leave the others where they are.
- Done when: no entry of `src/backlog/` describes a wish or a problem that this file lacks and `swcs` has.
- Related: std.compiler.020
