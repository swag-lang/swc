# Compiler Frontend Backlog

This file owns lexer, parser, semantic analysis, type resolution, and diagnostic work. Workspace scheduling and reuse belong in [compiler.build.md](compiler.build.md); code emission belongs in [compiler.codegen.md](compiler.codegen.md).

### compiler.frontend.001 — Imported generic bodies intermittently duplicate a binding

- Evidence: a six-worker DevMode script smoke (`python tools/tool.py scripts dm smoke`) once stopped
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
  Release runs with six workers have not reproduced it. Neither did 180 fresh-work-root runs of
  that file alone with the DevMode compiler (2, 8 and 16 workers, `--rebuild`), nor 150 runs of
  `bin/unittests/native/inline` from six processes sharing one output directory; the only failures
  there were `cmd_err_native_artifact_start_failed` on the shared test executable, a collision of
  the concurrent runs themselves and not a null diagnosis.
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
  The by-reference rejection has its own diagnostic fixture, and
  `errors/sema/closure_capture_let_by_ref_lifecycle.swg` adds a lifecycle type captured from a
  free function, a method that names its receiver and a returning closure. On Linux, both
  compilers diagnose those shapes and 13 variants over the real `String` (inferred type,
  `catch` result, loop variable, renamed capture, nested closure) without a host exception.
- Next: reproduce on Windows only: build Swag Capture with the DevMode compiler, restore a
  by-reference `let` capture in a journey helper, and report the compiler frame of the exception.
- Done when: the reduced build rejects the invalid capture without a host exception in both
  compiler configurations, and valid enclosing-context captures still compile.

### compiler.frontend.007 — Suppress dependent errors while keeping independent diagnostics

- Evidence: [the semantic wait checker](../src/Compiler/Sema/Helpers/SemaCycle.cpp)
  suppresses stalled dependency reports once an error is known. Failed constants, aliases,
  field types, return types, impl blocks, enums, generic bodies and `#static if` conditions
  leave each a single report beside an independent error
  (`errors/sema/cascade_independent_errors.swg`). A failed `using` still hides an independent
  unknown name that follows it, since it could have supplied the name. A module that fails to compile stops its importers from being analyzed.
- Next: find a cascade from a generic, imported or generated declaration that reports a second
  error. Probe an imported generic instance of a failed declaration and a mixin declaration
  that names a failed one. Only then decide whether a failed `using` may keep hiding every
  later unknown name in its scope.
- Done when: the primary and independent diagnostics remain visible, with no secondary
  report caused by the failed declaration in that fixture.
- Related: compiler.query.001, compiler.query.003.

### compiler.frontend.015 — A native suite run once ended on a Sema error without a diagnostic

- Evidence: a Linux Release `swc` running `tools/linux-tests.py native --build-cfg devmode
  --execution native` stopped three times in semantic analysis with
  `cmd_err_job_failed_silently` ("job 'Sema' returned an error without a diagnostic"), after
  more than 1200 files and no test; every direct rerun, with the DevMode compiler too, passed.
  A job fails silently when a symbol it waits on is ignored (`shouldAbortWait`) and no error
  is recorded yet. `SemaError::ignoreFailedSymbol` now records the error before it ignores
  the duplicate in `addSingleSymbolOrError` and in the overload duplicate check, as
  `ignoreCurrentFunctionOnError` already did. No run reproduced the report, so this window is
  the suspected cause, not a proven one. The report carries the node where the Sema job stopped.
- Next: when the report reappears, read its node. Look for another place that ignores a symbol
  (`setIgnored`) before the diagnostic that explains it is reported, or that returns
  `Result::Error` on an ignored dependency with no error recorded.
- Done when: the silent error is reduced to a cause and a reproducer, and fixed; or a long loop of
  the native stage shows no failure.

### compiler.frontend.017 — Attach precise source replacements to actionable diagnostics

- Evidence: a diagnostic now carries `DiagnosticEdit` (view, physical byte range, replacement) and
  prints it as an `edit` record with a digest of the source it was measured on. A uniquely
  resolved misspelled name (an unknown name, an unknown member) and the exact parser
  corrections (`&&`/`||`/`!` for `and`/`or`/`not`, `func` for `mtd` in an interface) offer one; a tie between names
  and generated, expanded or imported source offer none. [Clang attaches bounded edits through
  `FixItHint`](https://github.com/llvm/llvm-project/blob/main/clang/include/clang/Basic/Diagnostic.h#L78).
- Next: offer an insertion for a missing closing token only when the compiler can place it
  exactly; the token found instead says where the construct ends in no reliable way today, so
  `addReplaceEdit` still accepts no zero-length span. Removals are done: a stray `var` in a struct
  and a repeated access modifier remove the token and the blanks after it (`Diagnostic::addRemoveEdit`).
  `swc fix --edits <saved output>` applies the `edit` records of a run after checking each file's
  digest, previews with `--dry-run`, and refuses every file when one is stale; a query or MCP
  surface for the same records is open (compiler.query.003).
- Done when: selecting a suggestion repairs the diagnosed source span on the matching version,
  and a stale file is refused.
- Related: compiler.query.003, compiler.query.004, compiler.command.002.

### compiler.frontend.021 — A macro local captures a name of the caller through a nested macro

- Evidence: an `outer` macro that takes `stmt: #code(value: s32)`, declares `let hidden = "macro local"`
  and forwards the block with `inner() #code(v) { #inject(stmt, value = v) }` makes the caller's
  `outer() { let x: s32 = hidden + value }`, where `hidden` is an `s32` parameter of the caller, read
  the string: `binary operator '+' cannot be applied to types 'string' and 's32'`. An `opVisit` that
  forwards its block the same way fails too. Injecting the block without the inner macro is right.
- Next: find why the caller scope of a `#code` payload is replaced by the outer macro's scope when
  a second macro injects it, and add both forms to `bin/unittests/native/inline`.
- Done when: names of a caller block resolve in the caller at any depth of macro forwarding.

### compiler.frontend.022 — Explicit generic arguments stop at the first overload whose `where` fails

- Evidence: `func bound!{T}(e: *const T)->*const T where #typeof(#type T).kind == .Struct` and
  `func bound!{T}(e: *const T)->T where #typeof(#type T).kind != .Struct` exclude each other. The calls
  `bound(ref a)` and `bound(ref s)`, which infer `T`, choose the right one. `bound!{s32}(ref a)` reports
  `cannot use function 'bound' because its 'where' constraint evaluated to false`.
- Next: treat a failed constraint as a rejected candidate when the generic arguments are written,
  as inference does, and report it only when no candidate is left.
- Done when: explicit and inferred arguments select the same overload.

### compiler.frontend.023 — A value given as a generic type argument stops without a diagnostic

- Evidence: with `func apply!{T}(value: T)->T => value`, the call `apply!(4_s32, 5)` ends on
  `cmd_err_job_failed_silently` ("job 'Sema' returned an error without a diagnostic"), placed on the
  callee, on every run. The same call without `!` is accepted or diagnosed normally. A function
  literal among the arguments gives the same report.
- Next: find where resolving explicit generic arguments returns `Result::Error` for a value in the
  place of a type, and report the argument, the generic parameter it stands for, and the form that
  passes values. Add a fixture under `bin/unittests/errors/sema`.
- Done when: the call has one located diagnostic and no internal compiler error.
- Related: compiler.frontend.015.

### compiler.frontend.024 — An inlined receiver is resolved again in the caller in devmode

- Evidence: in the devmode configuration, `if not .state.grid.at(column, 1).usesReferences()`, where
  both methods are inline and `at` returns `.blocks.storage() + index`, reports
  `sema_err_auto_scope_missing_struct_member: struct 'Tile' has no field 'blocks'` when the enclosing
  loop variable is an argument of `at`. The release configuration accepts it, and `-j 1` changes
  nothing. Small copies of the shape pass. A trace shows the receiver bound as an implicit cast around
  the already inlined `at` in both failing calls of the AV1 decoder. The decoder stores the result of
  `at` in a local first.
- Next: in the receiver branch of the argument binding of `SemaInline.cpp`, rebuild the cast around the
  original call as `bindingInlineArgumentRef` does for the other arguments, and check that the
  receiver is still evaluated once. Reduce the AV1 shape to a test under `bin/unittests/native/inline`.
- Done when: a chained inline call compiles alike in both configurations.

### compiler.frontend.026 — Keep a bit cast passed to an inlined function

- Evidence: `toInt(cast #bit(f32, Math.byteSwap(bits)))`, where `toInt(sample: f32)` is a small private
  function and `bits` a `u32`, converts the integer value to `f32` instead of reinterpreting it: bytes
  3F 00 00 00 give 32767 instead of 16384. Storing the swapped value in a variable first is correct.
- Next: reduce the case without Core and check the substitution of an argument that is a bit cast of an
  inlined call.
- Done when: the direct and the stored form agree in JIT and native tests, in both configurations.

### compiler.frontend.027 — An inlined argument is sometimes not a value

- Evidence: on 2026-12-22 one Release build of Prism on Windows, with four other builds running, stopped on
  `softgpu/spirv/decoder.swg:238`, in the inline method `typeOf(index)` that returns `ref .mod.types[index]`:
  `'__inline_arg_66284' is not a value expression`, with the note that it is an integer. The same
  sources and compiler had built twenty minutes earlier, and 43 forced analyses since then passed,
  16 of them with the processor busy.
- Lead: the home of an inlined argument, wider since 7bbb6542c3, is read through a pre-resolved identifier
  whose value flag comes from `setSymbol`. Something clears or replaces that payload while the
  index expression waits for another type.
- Impact: a correct program is rejected, rarely, depending on the order of the semantic jobs.
- Next: make the diagnostic of this case print the payload kind and flags of the node, then repeat
  `sema --rebuild-module` on Prism with several `--num-cores` values until it occurs again.
- Done when: the cause is found and a test forces the job order that exposes it.
- Related: compiler.frontend.024, compiler.frontend.026.

### compiler.frontend.028 — Give a mixed float array literal a type that does not depend on its values

- Evidence: `let c = [0.5_f32, 0.25]` holds `f32`, `let c = [0.5_f32, 0.35]` holds `f64`: an unsuffixed
  literal takes the type of its neighbors only when `f32` holds it exactly. `0.5_f32 + 0.35` is `f32`
  in both cases. `let x: f32 = c[1]` then fails with `sema_err_cannot_cast` for one value and
  compiles for the other, and a loop over the literal may compute in `f64` unnoticed.
- Next: type the elements of an array literal as the operands of a binary operation are, and state
  the rule in the reference beside the deduction of array types.
- Done when: the element type follows from the types of the elements alone, with a sema test on an
  inexact value.

### compiler.frontend.029 — An anonymous record in a non-copyable generic struct is itself non-copyable

- Evidence: in the Video module, `FrameLanes!{F, Capacity}`, marked `#[Swag.NoCopy]`, held a field
  `queue: [Capacity] {lane: u32, rank: u64}`. `let oldest = .queue[.head]` was refused with
  `sema_err_cannot_copy_nocopy`, naming the type `{lane: u32, rank: u64}`. A named private struct
  with the same two fields compiles; `src/decode/framelanes.swg` uses `QueuedLane` for that reason.
- Lead: six reductions outside the module all compiled, so the order of the semantic jobs may matter.
  The attribute frame of the generic struct may still be current when its instantiation declares
  the anonymous one; see the attribute handling in `Sema.Attributes.cpp` and `Sema.Struct.cpp`.
- Impact: a correct program is rejected, and the message blames a type that has no attribute.
- Next: put the anonymous record back in `framelanes.swg` to reproduce, then print the attribute flags of
  the anonymous struct where it is declared.
- Done when: the anonymous record compiles there and a native test covers the shape.

### compiler.frontend.030 — A method named without a call crashes the compiler as a variadic argument

- Evidence: the published Linux Release compiler stops with a segmentation fault after `sema ok` on this
  program. Passed to a `u32` parameter, the same expression is refused with a diagnostic.

  ```swag
  struct Rate { value: u32 }
  impl Rate { mtd const numerator()->u32 => .value }
  func sink(values: ...)->u64 => values.count
  #main { let rate: Rate; Swag.require(sink(rate.numerator) == 1) }
  ```

- Impact: forgetting the parentheses in a `Format.toString` argument crashes the build without a location.
  Through `let x = rate.numerator`, the same argument compiles: `x` is a function that has lost `rate`,
  and the program crashed when it formatted such a value.
- Next: refuse a method reached through a value and not called as a variadic argument, and decide whether
  an untyped `let` may drop the receiver without a message.
- Done when: the program above gets a diagnostic that suggests the call, with a sema test.
