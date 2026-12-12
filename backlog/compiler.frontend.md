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

### compiler.frontend.004 — Preserve parameters when specializing an imported generic method

- Evidence: a forced standard-library rebuild once stopped with `unknown symbol 'arr'` inside
  `Array.opSet(arr: const [..] T) where Reflection.canCopy(T)` of the generated core API
  (`array.swg`), while checking `Array` with `T = u8` for a dependent rebuilt against a
  just-republished core API. The parameter is declared on the line above, and an unchanged
  rerun passed. Isolated replays, `--randomize` seeds and multi-process rounds never
  reproduced it, so the race looks internal to sema of a generic method instantiated from an
  imported API that several modules share. A warm Swag Capture build hit the same `Array.opSet`
  diagnostic with `T = FileInfo`; a forced dependency rebuild and the following warm build passed.
  On Linux, with Release and DevMode compilers, about 60 incremental Swag Capture and `gui`
  rebuilds (editing `gui` and application sources and tests, retained `core`, 4 to 32 workers)
  and 95 cycles of a reduced three-module workspace (a library
  `Vec!{T}.opSet(arr: [..] const T) where ...` with the aliasing self-call, a middle module
  storing `catch enumerate() orelse {}`, an application test, editing each level) never
  reproduced it.
- Next: the lookup fails only when the body walk lacks the parameter scope. Check whether any
  second walk of a cloned impl block or method body (a cached generic run keyed by task
  context, a paused walk resumed elsewhere) can re-enter the declaration without registering
  its parameters. The DevMode `Sema::waitIdentifier` check names a body that waits on its own
  parameter; preserve that report and the import state on recurrence, then replay with
  controlled scheduler seeds.
- Done when: the ordering is proved safe by construction or the race is reproduced and fixed
  with a regression case in the `workspace` suite covering retained and rebuilt dependencies.
- Related: compiler.frontend.001, compiler.build.119.

### compiler.frontend.005 — Reject invalid by-reference captures without a host exception

- Evidence: a Windows Swag Capture build raised a host exception while diagnosing a closure with
  a by-reference `let String` capture. The nearby implicit-receiver alias now resolves in the
  enclosing context, and generic value-capture and valid `.main` cases have native regressions.
  The by-reference rejection has its own diagnostic fixture; that fixture has yet to account for
  the host exception in the application path.
- Next: reduce the original by-reference capture with its application types and report both its
  source diagnostic and the compiler frame if the host exception recurs.
- Done when: the reduced build rejects the invalid capture without a host exception in both
  compiler configurations, and valid enclosing-context captures still compile.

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
- Related: compiler.query.001, compiler.query.003.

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
  A third Release run of the native stage hit it once; twenty direct reruns of the same
  command passed. The report now carries the node where the Sema job stopped.
- Next: run the stage in a loop with the DevMode compiler, which checks more invariants, and
  reduce the next failure from the node its report names.
- Done when: the silent error is reduced to a cause and a reproducer, and fixed; or the job
  reports its origin and a long loop shows no failure.

### compiler.frontend.017 — Attach precise source replacements to actionable diagnostics

- Evidence: `Diagnostic` carries located elements and can append a did-you-mean note. Neither the
  note nor the spans encode an actual insertion, removal or replacement. [Clang attaches bounded
  edits through `FixItHint`](https://github.com/llvm/llvm-project/blob/main/clang/include/clang/Basic/Diagnostic.h#L78).
- Next: represent a diagnostic edit with its originating source version and physical byte range.
  Start with an unambiguous parser correction and a uniquely resolved misspelled identifier.
  Connect suggestions to explicit preview or an editor action using the existing output grammar.
- Done when: selecting a suggestion repairs the diagnosed source span on the matching version,
  and ambiguous, stale or generated-only ranges do not produce a misleading applicable edit.
- Related: compiler.query.003, compiler.query.004, compiler.command.002.

### compiler.frontend.018 — An outer implementation hides methods on its nested type

- Evidence: Linux Release `swc sema -bc release -j 1` reports `sema_err_unknown_symbol` at both
  calls to `read` below. Removing only `impl Outer` makes `check` resolve the method.

  ```swag
  struct Outer
  {
      struct Nested
      {
          value: u32
      }
  }

  impl Outer.Nested
  {
      mtd read()->u32 => .value
  }

  func check()->u32
  {
      var value: Outer.Nested
      return value.read()
  }

  impl Outer
  {
      func check()->u32
      {
          var value: Nested
          return value.read()
      }
  }
  ```

- Next: trace the symbol table chosen for a qualified nested `impl` when the parent type also
  has an `impl` block.
- Done when: both calls resolve the same method regardless of declaration order, with a focused
  semantic regression test.

### compiler.frontend.019 — Read-only member checks crash on an implementation that is not a struct's

- Evidence: the Linux Release `swc` crashes with SIGSEGV in about half
  the builds of `std/shader` with its cook-based cache (std.prism.024 Stage 4b), from
  `swc build --workspace bin/std --workspace-module shader --build-cfg release` after a change to
  any of its files, and in the tests built over it. The stack is `SymbolStruct::genericRootOrSelf`
  from `inDeclaringType` (`SemaAccess.cpp`, at `impl->symStruct()->genericRootOrSelf()`), from
  `SemaAccess::markUnwritableMemberAccess` and `resolveMemberAccess`. `SymbolImpl::symStruct`
  reads a union that holds an enum when the impl is an enum's and only asserts `isForStruct`,
  which a Release build does not check, and `inDeclaringType` takes `sema.frame().currentImpl()`
  for granted as a struct's. The rate changes with unrelated declarations (removing parts of
  `cache.swg` moved it between 0 and 4 crashes in 12 builds), and one variant failed every build
  with a wrong `sema_err_no_overload_match` on `Slice.sort` inside `Array!{T}` for an unrelated
  struct of `layout.swg`, so the impl the frame names may also be stale, from another job.
- Next: check `impl->isForStruct()` before `symStruct()` in `inDeclaringType`, then loop the build
  above with the DevMode compiler, whose assertion names the impl and the member, to find why
  the frame holds that impl.
- Done when: fifty builds of `std/shader` in a row pass, with a semantic test of a read-only
  member read from an enum's `impl` and from an interface `impl`.
- Related: compiler.frontend.001, compiler.frontend.014
