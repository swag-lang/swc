# Compiler Frontend Backlog

This file owns lexer, parser, semantic analysis, type resolution, and diagnostic work. Workspace scheduling and reuse belong in [compiler.build.md](compiler.build.md); code emission belongs in [compiler.codegen.md](compiler.codegen.md).

### compiler.frontend.001 — Imported generic bodies intermittently duplicate a binding

- Evidence: a six-worker DevMode script smoke (`tools/scripts.bat dm smoke`) once stopped
  while checking `asciiart.swgs`. The generated core API's `hashtable.swg` reported local
  `mask` as already defined, and the previous-definition note pointed at the same
  declaration, in specialization `HashTable(string, ConcatBufferPosition)`. Isolated and
  complete reruns passed, and the cause is unestablished.
- Next: the DevMode compiler stops when a conflict names two symbols of one declaration node
  (`SemaError::raiseSymbolConflict`), naming the function. When it fires, replay the cached
  script import alongside module builds from that report. Capture generic-instance
  ownership, parameter-scope restoration and semantic restarts around the binding, and
  compare with the parent compiler before attributing the failure to parsing, publication
  or scheduling.
- Done when: a bounded reproducer identifies the duplicate visitation or publication, the
  root cause is fixed, and the script passes repeated parallel imports with six workers.
- Related: compiler.frontend.004

### compiler.frontend.002 — Isolate a transient null-capture diagnosis in a macro binding

- Evidence: a Release native run once diagnosed twelve null dereferences at `total += seed`
  in `bin/unittests/native/inline/binding_visit_growth.swg`, a diagnostic emitted before the
  micro optimization loops. It failed once with the original session output and work roots,
  then passed with fresh roots and with the same source outside the checkout. Cache or
  work-directory state is therefore not yet separated from scheduling. Repeated filtered
  Release runs with six workers have not reproduced it.
- Next: when it reappears, preserve the failing pre-sanity capture lowering and its output
  and work roots. Then separate cache reuse from shared code-generation state when the
  macro's closure is cloned.
- Done when: a stable reproducer identifies the cause, the correction passes that reproducer
  repeatedly, and the full native suite remains green.

### compiler.frontend.003 — Aligned node references collapse semantic metadata partitions

- Evidence: `NodePayload` selects its shard with `nodeRef.get() % NODE_PAYLOAD_SHARD_NUM`
  (16 shards). The reference is an AST byte offset aligned
  to at least eight bytes, so only two shards receive payload storage or side-table entries.
  Side-table readers answer an absent entry from a per-node bit instead of their shard count
  (folded source symbols excepted). Payload storage writes (`storeMutex`, taken by every stored
  symbol, symbol list and substitute) and every side-table write still contend on those two
  shards.
- Failed attempt: hashing every selector kept generated code identical, but it raised peak
  committed memory (median +17% on `core`, +3% on `gui`) by spreading small payloads over more
  16 KiB pages, with no clear compile-time win.
- Next: separate payload-page allocation from the shard choice, or reduce initial storage
  without reducing the supported contiguous symbol-list size. Compare
  one-worker and parallel rebuilds on both modules under stable load.
- Done when: the partitioning improvement has concurrent read/write coverage and a measured
  compilation-time benefit with its memory cost explicitly bounded.

### compiler.frontend.004 — An imported generic method once lost its own parameter

- Evidence: a forced standard-library rebuild once stopped with `unknown symbol 'arr'` inside
  `Array.opSet(arr: const [..] T) where Reflection.canCopy(T)` of the generated core API
  (`array.swg`), while checking `Array` with `T = u8` for a dependent rebuilt against a
  just-republished core API. The parameter is declared on the line above, and an unchanged
  rerun passed. Isolated replays, `--randomize` seeds and multi-process rounds never
  reproduced it, so the race looks internal to sema of a generic method instantiated from an
  imported API that several modules share.
- Next: the DevMode compiler stops at the wait itself when a body waits on one of its own
  parameters (`Sema::waitIdentifier`), naming the function. When it fires, keep the failing
  process's full log and rerun that exact command under `--randomize --seed` sweeps.
- Done when: the ordering is proved safe by construction or the race is reproduced and fixed
  with a regression case in the `workspace` suite.
- Related: compiler.frontend.001

### compiler.frontend.005 — Reject invalid closure captures without a host exception

- Evidence: while compiling a Swag Capture journey with both a by-reference capture of a `let String` and an unqualified `.main` capture expression, `swc.exe` reported the source diagnostics but also raised `0xC0000005` during semantic parsing at the capture expression. Correcting the source removed the exception.
- Evidence: Linux Release also faults in `buildClosureCaptureSymbols` while resolving
  `func|layout = .layout, target|` passed directly to the generic print worker. The closure
  has only value captures. A standalone native test reproduced the fault as an assertion on an
  invalid capture type when `.value` was captured through an explicit alias in a generic callback.
  Closure capture initializers now resolve in the enclosing function context before entering the
  closure body; the regression passes in JIT and native execution with both DevMode and Release
  compilers. Binding `.layout` to a named local before capturing it avoids the original fault.
- Reductions: the by-reference capture of a `let string` remains an expected-diagnostic fixture.
  Resolving closure capture initializers in the enclosing scope makes the former `.main` negative
  case valid; it now runs as a positive native regression beside the generic `.value` capture.
- Next: recover the original Swag Capture journey and reduce its by-reference `let String` capture
  to explain the remaining host exception.
- Done when: the remaining by-reference failure is explained and regression coverage verifies its
  intended behavior under both compiler executables.

### compiler.frontend.006 — Verify runtime fault evidence across Windows run modes

- Evidence: the [bounds and panic fixtures](../src/Unittest/Compiler/Test.Compiler.Failure.cpp)
  exercise index, slice and count faults in scripts, JIT tests and native tests on Linux.
  Windows needs execution coverage for the same diagnostics and termination paths.
- Next: run the DevMode filesystem tests on Windows. Check that the native runner records
  the failed test and that a script reports the fault once and runs its drop hooks.
- Done when: the decisive values and original source location agree across the three modes,
  and a compile-time panic remains distinguishable from a script runtime panic.
- Related: compiler.command.test.001, compiler.command.002, compiler.safety.032.

### compiler.frontend.007 — Suppress dependent errors while keeping independent diagnostics

- Evidence: [the semantic wait checker](../src/Compiler/Sema/Helpers/SemaCycle.cpp)
  suppresses stalled dependency reports once an error is known. Pending identifier lookups
  still report individually. Ordinary failed aliases, initializers and function signatures
  already leave independent errors visible.
- Next: reduce a cascading error from generic, imported or generated declarations to a
  fixture alongside an independent error. Suppress the dependent lookup only when it can
  be linked to the failed declaration or publication.
- Done when: the primary and independent diagnostics remain visible, with no secondary
  report caused by the failed declaration in that fixture.
- Related: compiler.frontend.006, compiler.query.001, compiler.query.003.

### compiler.frontend.012 — Let a script's top-level `#run` see the script's declarations

- Evidence: a top-level `#run` block in a `.swgs` script, or in a file a setup `#load` reads,
  reports `sema_err_unknown_symbol` for a function, constant or struct of that same file,
  declared before or after it, and for every imported module (`Core`). The same block in a
  module's `src` file passes, as does `const V = #run f()` and a call from `#main` in the
  script. This is the setup split, by design:
  [filterScriptModuleSetupChild](../src/Compiler/Sema/Ast/Sema.Block.cpp) classifies every
  top-level `#run` block of such a file as a module setup directive, so it is analyzed and
  executed only by the separate setup compiler
  (`CompilerInstance::captureModuleSetupSnapshot`), which skips the file's ordinary
  declarations and runs before any import is resolved; the ordinary pass then skips the
  block. That is how `bin/examples/scripts/flappy.swgs` sets its build configuration. It
  contradicts the order independence the reference states with this very form
  (`#run { functionDeclaredLater() }` in `002_003_global_declaration_order.swg`), and the
  diagnostic gives no hint; the scripts section of `002_002_source_files.swg` and the `#load`
  section of `002_001_workspaces_modules_and_dependencies.swg` do not mention it.
- Next: decide how a script states its setup. Either mark setup explicitly (a dedicated setup
  block or directive, so a plain top-level `#run` is ordinary source everywhere, migrating
  `flappy.swgs`), or keep the rule, document it on the scripts and `#load` pages, and attach
  a note to an unknown name inside a setup `#run` of a script or loaded file that points to
  `#main` or a `#run` expression.
- Done when: a script whose top-level `#run` calls a later function of the same script either
  compiles and runs, or is rejected with a diagnostic that names the setup rule, and the
  reference states the rule that holds; a `bin/unittests/workspace` script stage covers it.

### compiler.frontend.013 — An inline call mishandles a type value passed through an aggregate argument

- Evidence: with `#[Swag.Inline] func take(u: P)` and `struct P { n: s32, type: typeinfo }`,
  the call `take(P{n: 1, type: f32})` is rejected with `sema_err_cannot_cast` ("has type 'f32',
  but the field needs 'typeinfo'"). The untyped `take({n: 1, type: f32})` form ends in an
  internal "Sema returned an error without a diagnostic". The same calls compile when `take` is
  not inline. A tagged-union case argument such as `put(.SetShaderParam{param: p, type: f32})`
  takes the same path, which is why `Painter.putCommand` is not marked `Swag.Inline`.
- Next: find where the inline binding analyzes the cloned argument without the field's `typeinfo`
  binding type, and give it the context that the real call pass gives.
- Done when: both spellings compile and run for an inline and a non-inline callee, a
  `bin/unittests/sema` case covers them, and `Painter.putCommand` can be inline again.

### compiler.frontend.014 — Purity, and the pure calls folded with it, depend on which function body finishes first

- Evidence: one Release `swc` building `tools/codegen-benchmark/kernels/swag/fib.swg` six times
  with `--rebuild` produced two executables: four folded `fib(42)` into `267914296` (2 ms run),
  two kept the recursive call (1040 ms). `SemaJIT::tryRunConstCall` returns before waiting when
  `supportsConstCallJit` fails, and an unfinished callee is not yet `Pure`. `computePurityFlag`
  reads `isPure()` of each callee when the caller's body completes, so a caller's purity changes
  with the order too, and `SemaInline` reads the same flag. Waiting on the callee is not a fix: a
  `SemaWaitSymSemaCompleted` cycle, as mutual recursion with constant arguments makes, is a
  reported error.
- Next: store each body's local purity and its direct callees at completion, and resolve
  purity over the call graph with a fixed point (cycles decided one way, not by timing), at a
  point where every callee of the module is complete, as compiler.optimization.108 requires; then
  fold optional pure calls there, or only once the result is final.
- Done when: repeated builds of the same sources give identical executables across worker counts,
  a workspace or native case pins one deterministic outcome for `fib(42)`, a pure helper chain and
  two mutually recursive pure functions, and no valid program gains a wait-cycle error.
- Related: compiler.optimization.108, compiler.optimization.110.

### compiler.frontend.015 — A native suite run once ended on a Sema error without a diagnostic

- Evidence: a Linux Release `swc` running `tools/linux-tests.py native --build-cfg devmode
  --execution native` stopped once in semantic analysis with
  `cmd_err_job_failed_silently` ("job 'Sema' returned an error without a diagnostic"), after
  1227 files and no test. Four complete reruns of the stage and twelve direct reruns of its
  command (`--num-cores 0`, 4 vCPU) passed, with that compiler and its predecessor.
  A second Linux Release `swc` hit it the same way after 1239 files; two complete reruns of
  the stage passed.
- Next: run the stage in a loop with the DevMode compiler, which checks more invariants, and
  have the job report which node and function returned the error, so one failure names its
  source.
- Done when: the silent error is reduced to a cause and a reproducer, and fixed; or the job
  reports its origin and a long loop shows no failure.

### compiler.frontend.016 — Imported comparison read unfinished reflection metadata

- Evidence: the Windows Release compiler building `aoc2018` with `-bc devmode` raised
  `EXCEPTION_ACCESS_VIOLATION` on a read at `0x2c` inside the imported `core.dll`. The
  semantic job was evaluating `Reflection.canCompare(T)` in the generated `sort.swg`
  API. The retained DLL maps the fault to `__concreteAlias`, called with a null
  descriptor by `__containsDynamicSubobject` while it traversed `usingFields`.
  The original DevMode compiler reproduced the same fault with `tools/examples.bat dm build
  aoc2018 -bc devmode --rebuild-module --seed 9`. Ordinary warm and cold builds can pass.
- Cause: a semantic pause leaves wired nodes in an unfinished dependency cycle. An unrelated
  successful walk used to publish the shared queue, exposing those nodes to JIT calls. A probe
  observed `string` and `void` becoming visible while their `TypeInfoNative` descriptor still
  had an unwired `using` field. The `core.dll` cast reads metadata owned by the consumer compiler.
- Corrected behavior: publish the reverse mappings from the successful walk once all its
  dependencies are wired. Revisit unpublished nodes after a pause and reuse their allocations.
- Reduction: a standalone `Reflection.canCompare(s32)` plus `Slice.sort` build with the same
  seed passed with the original compiler. The original seed depends on the surrounding semantic
  jobs. The compiler test `Compiler_TypeInfoWaitsForAnUnfinishedDependencyCycle` forces the
  semantic pause, completes an independent graph, and requests the recursive link before and
  after the pending symbol completes. It fails with the old publication rules and passes with
  the fix.
